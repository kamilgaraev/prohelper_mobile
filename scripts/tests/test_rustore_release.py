import base64
import hashlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, call, patch


SCRIPTS_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS_DIR))

import rustore_release


REPOSITORY_ROOT = SCRIPTS_DIR.parent


class ReleaseTagTest(unittest.TestCase):
    def test_parses_android_release_tag(self):
        version = rustore_release.parse_release_tag("android-v1.2.0+42")

        self.assertEqual(version.name, "1.2.0")
        self.assertEqual(version.code, 42)

    def test_rejects_non_positive_version_code(self):
        with self.assertRaisesRegex(ValueError, "versionCode"):
            rustore_release.parse_release_tag("android-v1.2.0+0")

    def test_rejects_unexpected_tag(self):
        with self.assertRaisesRegex(ValueError, "android-v"):
            rustore_release.parse_release_tag("v1.2.0")


class ReleaseArtifactVerificationTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.run_id = "36399900001"
        self.release_tag = "android-v1.0.31+38"
        self.repository = "kamilgaraev/prohelper_mobile"
        self.commit_sha = "a" * 40
        self.run_metadata = {
            "id": int(self.run_id),
            "path": ".github/workflows/rustore-build.yml@refs/tags/android-v1.0.31+38",
            "event": "push",
            "status": "completed",
            "conclusion": "success",
            "head_branch": self.release_tag,
            "head_sha": self.commit_sha,
            "repository": {"full_name": self.repository},
            "head_repository": {"full_name": self.repository},
        }
        self.aab = self.root / "app-release.aab"
        self.aab.write_bytes(b"signed app bundle bytes")
        self.digest = hashlib.sha256(self.aab.read_bytes()).hexdigest()
        self.provenance = self.root / "provenance.json"
        self.provenance.write_text(
            json.dumps(
                {
                    "run_id": int(self.run_id),
                    "repository": self.repository,
                    "workflow_path": rustore_release.BUILD_WORKFLOW_PATH,
                    "event": "push",
                    "ref": f"refs/tags/{self.release_tag}",
                    "ref_name": self.release_tag,
                    "ref_type": "tag",
                    "commit_sha": self.commit_sha,
                    "aab_sha256": self.digest,
                }
            ),
            encoding="utf-8",
        )
        self.run_metadata_path = self.root / "run.json"
        self.run_metadata_path.write_text(json.dumps(self.run_metadata), encoding="utf-8")

    def test_cli_outputs_only_verified_source_sha(self):
        result = subprocess.run(
            [sys.executable, str(SCRIPTS_DIR / "rustore_release.py"), "verify-run",
             "--run-metadata", str(self.run_metadata_path), "--run-id", self.run_id,
             "--release-tag", self.release_tag, "--repository", self.repository, "--print-sha"],
            capture_output=True, text=True, check=True,
        )
        self.assertEqual(result.stdout.strip(), self.commit_sha)

    def test_accepts_signed_aab_only_from_successful_matching_build_run(self):
        actual = rustore_release.verify_release_artifact(
            aab_path=self.aab,
            provenance_path=self.provenance,
            run_metadata=self.run_metadata,
            run_id=self.run_id,
            expected_sha256=self.digest,
            release_tag=self.release_tag,
            repository=self.repository,
        )

        self.assertEqual(actual, self.digest)

    def test_rejects_hash_mismatch_before_ru_store_client_is_created(self):
        args = SimpleNamespace(
            tag=self.release_tag,
            aab=self.aab,
            expected_sha256="0" * 64,
            version_id=None,
            whats_new="Исправили ошибки",
            min_android_version=5,
            priority_update=0,
        )
        with patch("rustore_release.create_client") as create_client:
            with self.assertRaisesRegex(rustore_release.RuStoreError, "SHA-256"):
                rustore_release.submit_release(args)

        create_client.assert_not_called()

    def test_rejects_failed_or_unrelated_workflow_run(self):
        failed_run = dict(self.run_metadata, conclusion="failure")
        wrong_workflow = dict(
            self.run_metadata,
            path=".github/workflows/other.yml@refs/tags/android-v1.0.31+38",
        )

        for run in (failed_run, wrong_workflow):
            with self.subTest(run=run):
                with self.assertRaises(rustore_release.RuStoreError):
                    rustore_release.verify_build_run(
                        run,
                        run_id=self.run_id,
                        release_tag=self.release_tag,
                        repository=self.repository,
                    )


class AuthenticationTest(unittest.TestCase):
    def test_builds_signature_message_from_key_and_timestamp(self):
        captured = {}

        def signer(private_key, message):
            captured["private_key"] = private_key
            captured["message"] = message
            return b"signature"

        payload = rustore_release.build_auth_payload(
            key_id="123",
            private_key="private-key",
            timestamp="2026-08-11T10:00:00.000+00:00",
            signer=signer,
        )

        self.assertEqual(captured["private_key"], "private-key")
        self.assertEqual(
            captured["message"], b"1232026-08-11T10:00:00.000+00:00"
        )
        self.assertEqual(payload["keyId"], "123")
        self.assertEqual(payload["signature"], base64.b64encode(b"signature").decode())


class ApiContractTest(unittest.TestCase):
    @patch("rustore_release.create_client")
    def test_inspection_is_read_only_and_omits_urls_and_unrelated_fields(self, create_client):
        client = create_client.return_value
        client.version_record.return_value = {
            "versionId": 734, "versionStatus": "DRAFT", "versionName": "1.0.1",
            "versionCode": 5, "publishType": "MANUAL", "secret": "private-value",
        }
        client.version_details.return_value = {
            "packages": [{"apkUid": "apk-id", "isMainApk": True, "verCode": 5}],
            "fileUids": [{"fileUid": "file-id", "type": "AAB", "fileUrl": "private-url"}],
            "unrelated": "private-value",
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=734, inspect_only=True,
            )
            with patch("sys.stdout", new_callable=io.StringIO) as output:
                rustore_release.submit_release(args)
            report = json.loads(output.getvalue())
        self.assertEqual(report["version"]["versionStatus"], "DRAFT")
        self.assertEqual(report["fileUids"][0]["fileUid"], "file-id")
        self.assertNotIn("private", output.getvalue())
        self.assertEqual(client.method_calls, [call.authenticate(), call.version_record(734),
                                              call.version_details(734)])

    def test_extracts_successful_body(self):
        self.assertEqual(
            rustore_release.require_ok({"code": "OK", "body": 734}),
            734,
        )

    def test_rejects_error_response_without_exposing_payload(self):
        with self.assertRaisesRegex(rustore_release.RuStoreError, "Доступ запрещён"):
            rustore_release.require_ok(
                {"code": "ERROR", "message": "Доступ запрещён", "body": "secret"}
            )

    def test_builds_manual_release_draft(self):
        self.assertEqual(
            rustore_release.build_draft_payload(
                whats_new="Исправили ошибки",
                min_android_version=5,
            ),
            {
                "whatsNew": "Исправили ошибки",
                "publishType": "MANUAL",
                "partialValue": 100,
                "minAndroidVersion": 5,
            },
        )

    def test_allows_publication_only_for_approved_version(self):
        self.assertEqual(
            rustore_release.publication_action("READY_FOR_PUBLICATION"),
            "publish",
        )
        self.assertEqual(rustore_release.publication_action("ACTIVE"), "skip")
        with self.assertRaisesRegex(rustore_release.RuStoreError, "MODERATION"):
            rustore_release.publication_action("MODERATION")

    @patch("rustore_release.create_client")
    def test_resumes_uploaded_bundle_without_uploading_again(self, create_client):
        proof_patch = patch("rustore_release.verified_upload_source", return_value="a" * 40)
        proof = proof_patch.start()
        self.addCleanup(proof_patch.stop)
        client = create_client.return_value
        client.version_record.return_value = {
            "versionId": 2064757837, "versionStatus": "DRAFT",
            "versionName": "1.0.1", "versionCode": 5,
        }
        client.version_details.return_value = {
            "versionId": 2064757837,
            "versionStatus": "DRAFT",
            "publishType": "MANUAL",
            "packages": [],
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=2064757837, resume_uploaded=True,
            )
            rustore_release.submit_release(args)

        client.create_draft.assert_not_called()
        client.upload_aab.assert_not_called()
        client.version_details.assert_called_once_with(2064757837)
        client.commit_draft.assert_called_once_with(2064757837, 0)
        proof.assert_called_once_with(args)
        self.assertEqual(client.method_calls, [
            call.authenticate(), call.version_record(2064757837), call.version_details(2064757837),
            call.authenticate(), call.commit_draft(2064757837, 0),
        ])

    @patch("rustore_release.create_client")
    def test_refuses_unverified_uploaded_draft_before_commit(self, create_client):
        proof_patch = patch("rustore_release.verified_upload_source", return_value="a" * 40)
        proof_patch.start()
        self.addCleanup(proof_patch.stop)
        valid = {
            "versionId": 734, "versionStatus": "DRAFT", "publishType": "MANUAL",
            "packages": [{"isMainApk": True, "verName": "1.0.1", "verCode": 5}],
        }
        invalid_details = [
            dict(valid, versionId=735), dict(valid, versionId="734"),
            dict(valid, versionStatus="MODERATION"),
            dict(valid, versionStatus="READY_FOR_PUBLICATION"),
            dict(valid, publishType="INSTANTLY"), dict(valid, packages=[{}, {}]),
            dict(valid, packages=[None]), dict(valid, packages=[{}]),
            dict(valid, packages=[{"isMainApk": False, "verName": "1.0.1", "verCode": 5}]),
            dict(valid, packages=[{"isMainApk": True, "verName": "1.0.0", "verCode": 5}]),
            dict(valid, packages=[{"isMainApk": True, "verName": "1.0.1", "verCode": 4}]),
            dict(valid, packages=[{"isMainApk": True, "verName": "1.0.1", "verCode": "5"}]),
        ]
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=734, resume_uploaded=True,
            )
            for details in invalid_details:
                with self.subTest(details=details):
                    create_client.reset_mock()
                    client = create_client.return_value
                    client.version_record.return_value = {
                        "versionId": 734, "versionStatus": "DRAFT",
                        "versionName": "1.0.1", "versionCode": 5,
                    }
                    client.version_details.return_value = details
                    with self.assertRaises(rustore_release.RuStoreError):
                        rustore_release.submit_release(args)
                    client.create_draft.assert_not_called()
                    client.upload_aab.assert_not_called()
                    client.commit_draft.assert_not_called()

    @patch("rustore_release.verified_upload_source", return_value="a" * 40)
    @patch("rustore_release.create_client")
    def test_created_draft_provenance_without_server_upload_confirmation_cannot_commit(self, create_client, proof):
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=734, resume_uploaded=True,
            )
            valid = {"versionId": 734, "versionStatus": "DRAFT", "versionName": "1.0.1", "versionCode": 5}
            for record in ({"versionId": 734, "versionStatus": "DRAFT"},
                           dict(valid, versionId=735), dict(valid, versionName="1.0.0"),
                           dict(valid, versionCode=4), dict(valid, versionCode="5"),
                           dict(valid, versionStatus="MODERATION")):
                with self.subTest(record=record):
                    create_client.reset_mock()
                    client = create_client.return_value
                    client.version_record.return_value = record
                    with self.assertRaisesRegex(rustore_release.RuStoreError, "не подтвердил"):
                        rustore_release.submit_release(args)
                    client.version_details.assert_not_called()
                    client.upload_aab.assert_not_called()
                    client.commit_draft.assert_not_called()

    @patch("rustore_release.create_client")
    def test_requires_original_upload_proof_before_recovery(self, create_client):
        args = SimpleNamespace(tag="android-v1.0.1+5", version_id=734, resume_uploaded=True)
        with self.assertRaisesRegex(rustore_release.RuStoreError, "исходной загрузки"):
            rustore_release.submit_release(args)
        create_client.assert_not_called()

    def test_unlisted_aab_requires_verified_upload(self):
        details = {"versionId": 734, "versionStatus": "DRAFT", "publishType": "MANUAL"}
        version = rustore_release.ReleaseVersion("1.0.1", 5)
        for packages in (None, []):
            details["packages"] = packages
            with self.assertRaises(rustore_release.RuStoreError):
                rustore_release.verify_uploaded_draft(details, 734, version)
            rustore_release.verify_uploaded_draft(details, 734, version, verified_upload=True)

    @patch("rustore_release.create_client")
    def test_requires_existing_id_for_uploaded_bundle_recovery(self, create_client):
        for version_id in (None, 0, -1, True, "734"):
            with self.subTest(version_id=version_id):
                args = SimpleNamespace(tag="android-v1.0.1+5", version_id=version_id,
                                       resume_uploaded=True)
                with self.assertRaises(rustore_release.RuStoreError):
                    rustore_release.submit_release(args)
        create_client.assert_not_called()

    @patch("rustore_release.urllib.request.urlopen")
    def test_gets_draft_details_for_selected_application_and_id(self, urlopen):
        details = {"versionId": 734, "versionStatus": "DRAFT", "packages": []}
        response = urlopen.return_value.__enter__.return_value
        response.read.return_value = json.dumps({"code": "OK", "body": details}).encode()
        response.status = 200
        client = rustore_release.RuStoreClient("ru.example.app", "test-key", "test-private-key")
        client.token = "test-token"
        self.assertEqual(client.version_details(734), details)
        request = urlopen.call_args.args[0]
        self.assertEqual(request.method, "GET")
        self.assertEqual(request.full_url,
                         "https://public-api.rustore.ru/public/v2/application/ru.example.app/version/734")

    @patch("rustore_release.urllib.request.urlopen")
    def test_connection_error_reports_kind_without_credentials_or_response(self, urlopen):
        urlopen.side_effect = rustore_release.urllib.error.URLError(
            ConnectionRefusedError("private token and response")
        )
        client = rustore_release.RuStoreClient("ru.example.app", "test-key", "private-key")
        client.token = "private-token"
        with self.assertRaises(rustore_release.RuStoreError) as error:
            client.version_details(734)
        self.assertIn("ConnectionRefusedError", str(error.exception))
        self.assertNotIn("private", str(error.exception))

    @patch("rustore_release.create_client")
    def test_refreshes_authentication_after_upload_before_commit(self, create_client):
        client = create_client.return_value
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=734, resume_uploaded=False,
            )
            rustore_release.submit_release(args)
        self.assertEqual(client.method_calls, [
            call.authenticate(), call.upload_aab(734, artifact),
            call.authenticate(), call.commit_draft(734, 0),
        ])

    @patch("rustore_release.create_client")
    def test_resumes_existing_draft_without_creating_another(self, create_client):
        client = MagicMock()
        create_client.return_value = client
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5",
                aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки",
                min_android_version=5,
                priority_update=0,
                version_id=2064757837,
            )

            rustore_release.submit_release(args)

        client.create_draft.assert_not_called()
        client.upload_aab.assert_called_once_with(2064757837, args.aab)
        client.commit_draft.assert_called_once_with(2064757837, 0)


class DraftCreationGuardTest(unittest.TestCase):
    def setUp(self):
        self.client = rustore_release.RuStoreClient("ru.example.app", "test-key", "test-private-key")
        self.client.token = "test-token"
        self.path = self.client.application_path + "/version"
        self.payload = {"whatsNew": "Исправили ошибки", "publishType": "MANUAL"}

    @staticmethod
    def page(records, **metadata):
        return {
            "content": records,
            "pageNumber": 0,
            "pageSize": 100,
            "totalElements": len(records),
            "totalPages": 1 if records else 0,
            **metadata,
        }

    def list_calls(self):
        return [
            call("GET", self.path + "?versionStatuses=DRAFT&filterTestingType=ALL&page=0&size=100"),
            call("GET", self.path + "?versionStatuses=DRAFT&filterTestingType=BETA&page=0&size=100"),
        ]

    def test_creates_only_after_both_complete_empty_lists(self):
        with patch.object(self.client, "_json_request", side_effect=[self.page([]), self.page([]), 734]) as request:
            self.assertEqual(self.client.create_draft(self.payload), 734)
            self.assertEqual(request.call_args_list, self.list_calls() + [call("POST", self.path, self.payload)])

    def test_refuses_any_existing_draft_in_either_group(self):
        record = {"versionId": 734, "versionStatus": "DRAFT", "whatsNew": "private-value"}
        for pages in ([self.page([record]), self.page([])], [self.page([]), self.page([record])]):
            with self.subTest(pages=pages), patch.object(self.client, "_json_request", side_effect=pages) as request:
                with self.assertRaisesRegex(rustore_release.RuStoreError, "DRAFT") as error:
                    self.client.create_draft(self.payload)
                self.assertIn("734", str(error.exception))
                self.assertNotIn("private-value", str(error.exception))
                self.assertEqual(request.call_args_list, self.list_calls())

    def test_refuses_malformed_or_incomplete_list_from_either_group(self):
        record = {"versionId": 734, "versionStatus": "DRAFT"}
        invalid_pages = [
            None, {}, {"content": []},
            {**self.page([]), "content": None},
            self.page([], pageNumber=1), self.page([], pageNumber=False),
            self.page([], pageSize=0), self.page([], pageSize=20),
            self.page([], totalElements=1, totalPages=1),
            self.page([], totalElements=False), self.page([], totalPages=1),
            self.page([record], totalElements=2), self.page([record], totalPages=2),
            self.page([record, record]), self.page([{"versionStatus": "DRAFT"}]),
            self.page([{"versionId": True, "versionStatus": "DRAFT"}]),
            self.page([{"versionId": 0, "versionStatus": "DRAFT"}]),
            self.page([{"versionId": 734, "versionStatus": "ACTIVE"}]),
        ]
        for invalid in invalid_pages:
            for pages in ([invalid, self.page([])], [self.page([]), invalid]):
                with self.subTest(pages=pages), patch.object(self.client, "_json_request", side_effect=pages) as request:
                    with self.assertRaisesRegex(rustore_release.RuStoreError, "список|выдач"):
                        self.client.create_draft(self.payload)
                    self.assertTrue(request.called)
                    self.assertTrue(all(item.args[0] == "GET" for item in request.call_args_list))

    def test_invalid_page_diagnostics_report_counts_and_types_without_values(self):
        for page, diagnostic in [(self.page([], totalPages=1), "totalPages=1, ожидается 0; len(content)=0"),
                                 (self.page([], totalElements="private-value"), "totalElements имеет тип str")]:
            with self.subTest(diagnostic=diagnostic), patch.object(self.client, "_json_request", return_value=page):
                with self.assertRaises(rustore_release.RuStoreError) as error:
                    self.client.create_draft(self.payload)
                self.assertIn(diagnostic, str(error.exception))
                self.assertNotIn("private-value", str(error.exception))

    @patch("rustore_release.write_github_output")
    @patch("rustore_release.create_client")
    def test_submit_with_existing_draft_stops_before_upload_and_commit(self, create_client, github_output):
        create_client.return_value = self.client
        record = {"versionId": 734, "versionStatus": "DRAFT"}
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=None, inspect_only=False,
            )
            with (patch.object(self.client, "authenticate"),
                  patch.object(self.client, "_json_request", side_effect=[self.page([record]), self.page([])]) as request,
                  patch.object(self.client, "upload_aab") as upload,
                  patch.object(self.client, "commit_draft") as commit):
                with self.assertRaisesRegex(rustore_release.RuStoreError, "DRAFT"):
                    rustore_release.submit_release(args)
                self.assertEqual(request.call_args_list, self.list_calls())
                upload.assert_not_called()
                commit.assert_not_called()
                github_output.assert_not_called()

    @patch("rustore_release.urllib.request.urlopen")
    def test_rejects_error_or_non_success_http_without_printing_payload(self, urlopen):
        response = urlopen.return_value.__enter__.return_value
        for status, payload in [(200, {"code": "ERROR", "message": "private-value"}),
                                (500, {"code": "OK", "body": self.page([])})]:
            with self.subTest(status=status):
                urlopen.reset_mock()
                response.read.return_value = json.dumps(payload).encode()
                response.status = status
                with self.assertRaises(rustore_release.RuStoreError) as error:
                    self.client.create_draft(self.payload)
                self.assertIn(f"HTTP {status}", str(error.exception))
                self.assertNotIn("private-value", str(error.exception))
                self.assertTrue(all(item.args[0].method == "GET" for item in urlopen.call_args_list))

    @patch("rustore_release.create_client")
    def test_inspection_without_id_lists_only_draft_identity_and_status(self, create_client):
        client = create_client.return_value
        client.draft_ids.return_value = [734, 735]
        with tempfile.TemporaryDirectory() as temp_dir:
            artifact = Path(temp_dir) / "app-release.aab"
            artifact.write_bytes(b"test signed bundle")
            args = SimpleNamespace(
                tag="android-v1.0.1+5", aab=artifact,
                expected_sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                whats_new="Исправили ошибки", min_android_version=5,
                priority_update=0, version_id=None, inspect_only=True,
            )
            with patch("sys.stdout", new_callable=io.StringIO) as output, patch("rustore_release.write_github_output") as github_output:
                rustore_release.submit_release(args)
            self.assertEqual(json.loads(output.getvalue()), {"drafts": [
                {"versionId": 734, "versionStatus": "DRAFT"},
                {"versionId": 735, "versionStatus": "DRAFT"},
            ]})
            github_output.assert_not_called()
        self.assertEqual(client.method_calls, [call.authenticate(), call.draft_ids()])


class UploadEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.metadata = {
            "id": 123, "path": ".github/workflows/rustore-submit.yml",
            "event": "workflow_dispatch", "head_branch": "main", "status": "completed",
            "head_sha": "a" * 40,
            "repository": {"full_name": "owner/repo"},
            "head_repository": {"full_name": "owner/repo"},
        }
        self.expected = dict(upload_run_id="123", build_run_id="456",
                             release_tag="android-v1.0.1+5", expected_sha256="b" * 64,
                             version_id=734, repository="owner/repo")
        self.prefix = "job\tСоздание черновика и отправка проверенного AAB\t2026-12-12T18:00:00.000Z "
        self.log = "\n".join(self.prefix + value for value in (
            "  BUILD_RUN_ID: 456", "  EXPECTED_SHA256: " + "b" * 64,
            "  RELEASE_TAG: android-v1.0.1+5", "Создана версия RuStore: 734",
        ))

    def test_accepts_matching_reviewable_workflow_and_upload_log(self):
        self.assertEqual(rustore_release.verify_upload_evidence(
            self.metadata, self.log, **self.expected), "a" * 40)

    def test_normalizes_original_uppercase_or_mixed_hash(self):
        for original_hash in (("b" * 64).upper(), "bB" * 32):
            with self.subTest(original_hash=original_hash):
                self.assertEqual(rustore_release.verify_upload_evidence(
                    self.metadata, self.log.replace("b" * 64, original_hash), **self.expected),
                    "a" * 40)

    def test_refuses_unrelated_or_pending_original_workflow(self):
        for change in ({"id": 124}, {"path": "other.yml"}, {"event": "pull_request"},
                       {"head_branch": "task/other"}, {"status": "in_progress"},
                       {"repository": {"full_name": "other/repo"}},
                       {"head_repository": {"full_name": "other/repo"}}, {"head_sha": "bad"}):
            with self.subTest(change=change), self.assertRaises(rustore_release.RuStoreError):
                rustore_release.verify_upload_evidence(dict(self.metadata, **change),
                                                       self.log, **self.expected)

    def test_refuses_changed_identity_missing_or_ambiguous_evidence(self):
        for old, new in (("456", "457"), ("b" * 64, "c" * 64), ("1.0.1+5", "1.0.2+6"),
                         ("734", "735"), ("Создание черновика и отправка проверенного AAB", "Проверка клиента RuStore")):
            with self.subTest(old=old), self.assertRaises(rustore_release.RuStoreError):
                rustore_release.verify_upload_evidence(self.metadata, self.log.replace(old, new),
                                                       **self.expected)
        for log in ("", self.log + "\n" + self.prefix + "Создана версия RuStore: 735",
                    self.log.replace(self.prefix, "")):
            with self.subTest(log=log), self.assertRaises(rustore_release.RuStoreError):
                rustore_release.verify_upload_evidence(self.metadata, log, **self.expected)


class WorkflowContractTest(unittest.TestCase):
    def test_build_workflow_validates_and_uploads_aab_without_store_api(self):
        workflow = (
            REPOSITORY_ROOT / ".github" / "workflows" / "rustore-build.yml"
        ).read_text(encoding="utf-8")

        self.assertIn('tags:\n      - "android-v*"', workflow)
        self.assertIn("workflow_dispatch:", workflow)
        self.assertIn("flutter analyze --no-fatal-infos --no-fatal-warnings", workflow)
        self.assertIn("flutter test", workflow)
        self.assertIn("flutter build appbundle --release", workflow)
        self.assertIn("actions/upload-artifact@", workflow)
        self.assertIn("provenance.json", workflow)
        self.assertIn("tr -d '\\r\\n\\t '", workflow)
        self.assertIn("RUSTORE_PROJECT_ID: ${{ vars.RUSTORE_PROJECT_ID }}", workflow)
        signing_step = workflow.split("      - name: Подготовка подписи Android", 1)[1].split(
            "      - name: Сборка Android App Bundle", 1
        )[0]
        self.assertIn("ANDROID_KEYSTORE_BASE64: ${{ secrets.ANDROID_KEYSTORE_BASE64 }}", signing_step)
        self.assertIn("ANDROID_KEY_ALIAS: ${{ secrets.ANDROID_KEY_ALIAS }}", signing_step)
        self.assertIn("ANDROID_KEY_PASSWORD: ${{ secrets.ANDROID_KEY_PASSWORD }}", signing_step)
        self.assertIn("ANDROID_STORE_PASSWORD: ${{ secrets.ANDROID_STORE_PASSWORD }}", signing_step)
        self.assertNotIn("ANDROID_KEYSTORE_BASE64:", workflow.split("      - name: Подготовка подписи Android", 1)[0])
        self.assertNotIn("RUSTORE_KEY_ID", workflow)
        self.assertNotIn("RUSTORE_PRIVATE_KEY", workflow)
        self.assertNotIn("rustore_release.py submit", workflow)
        self.assertNotIn("public-api.rustore.ru", workflow)
        self.assertRegex(workflow, r"actions/checkout@[0-9a-f]{40}")

    def test_submit_is_manual_and_guards_upload_with_successful_run_and_sha(self):
        workflow = (
            REPOSITORY_ROOT / ".github" / "workflows" / "rustore-submit.yml"
        ).read_text(encoding="utf-8")

        self.assertIn("group: rustore-submit-most\n", workflow)
        self.assertNotIn("group: rustore-submit-${{ inputs.build_run_id }}", workflow)
        self.assertIn("cancel-in-progress: false", workflow)
        self.assertNotIn('"$INSPECT_ONLY" == "true" && -z "$VERSION_ID"', workflow)
        self.assertIn("workflow_dispatch:", workflow)
        self.assertNotIn("\npush:", workflow)
        self.assertIn("build_run_id:", workflow)
        self.assertIn("expected_sha256:", workflow)
        self.assertIn("qa_attestation:", workflow)
        self.assertIn("I_VERIFIED_LOCAL_QA_AND_AAB_SHA256", workflow)
        self.assertIn("release_tag:", workflow)
        self.assertIn("VERSION_ID: ${{ inputs.version_id }}", workflow)
        self.assertIn('draft_args+=(--version-id "$VERSION_ID")', workflow)
        self.assertIn("resume_uploaded:", workflow)
        self.assertIn("RESUME_UPLOADED: ${{ inputs.resume_uploaded }}", workflow)
        self.assertIn('draft_args+=(--resume-uploaded --upload-run-id "$UPLOAD_RUN_ID"', workflow)
        self.assertIn("--attempt 1 --log", workflow)
        self.assertIn('verify-upload', workflow)
        self.assertLess(workflow.index('verify-upload'), workflow.index('RUSTORE_KEY_ID'))
        self.assertIn('verify-release-review.py "$upload_source_sha"', workflow)
        self.assertIn('"$RESUME_UPLOADED" == "true" && -z "$VERSION_ID"', workflow)
        self.assertIn("actions: read", workflow)
        self.assertIn("run-id: ${{ inputs.build_run_id }}", workflow)
        self.assertIn("name: rustore-aab-${{ inputs.build_run_id }}", workflow)
        self.assertIn("verify-run", workflow)
        self.assertIn("verify-artifact", workflow)
        self.assertNotIn("flutter build", workflow)
        self.assertNotIn("actions/upload-artifact@", workflow)

        verify_index = workflow.index("verify-artifact")
        run_verify_index = workflow.index("verify-run")
        download_index = workflow.index("Загрузка AAB из проверенного CI run")
        store_key_index = workflow.index("RUSTORE_KEY_ID")
        submit_index = workflow.index("Создание черновика и отправка")
        self.assertLess(run_verify_index, download_index)
        self.assertLess(download_index, verify_index)
        self.assertLess(verify_index, submit_index)
        self.assertLess(submit_index, store_key_index)
        self.assertRegex(workflow, r"actions/download-artifact@[0-9a-f]{40}")

    def test_publish_workflow_requires_manual_dispatch_and_production_environment(self):
        workflow = (
            REPOSITORY_ROOT / ".github" / "workflows" / "rustore-publish.yml"
        ).read_text(encoding="utf-8")

        self.assertIn("workflow_dispatch:", workflow)
        self.assertIn("version_id:", workflow)
        self.assertIn("environment: rustore-production", workflow)
        self.assertNotIn("push:", workflow)


if __name__ == "__main__":
    unittest.main()
