import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../data/ai_assistant_models.dart';
import '../data/ai_assistant_presentation.dart';

class AiAssistantPresentationView extends StatelessWidget {
  const AiAssistantPresentationView({
    super.key,
    required this.presentation,
    required this.sources,
    required this.evidence,
    required this.canOpenArticle,
    required this.onOpenArticle,
    required this.canOpenDocument,
    required this.onOpenDocument,
  });

  final AiAssistantPresentation presentation;
  final Map<int, AiAssistantPublishedSource> sources;
  final List<AiAssistantEvidenceModel> evidence;
  final bool canOpenArticle;
  final ValueChanged<AiAssistantKnowledgeSource> onOpenArticle;
  final bool canOpenDocument;
  final void Function(int index, AiAssistantPublishedSource source)
  onOpenDocument;

  @override
  Widget build(BuildContext context) {
    final numbers = <Object, int>{};
    final sourceNumbers = <int, int>{};
    final sourceItems = <(int, AiAssistantPublishedSource)>[];
    for (final MapEntry(key: index, value: source) in sources.entries) {
      sourceNumbers[index] = numbers.putIfAbsent(source.key, () {
        sourceItems.add((index, source));
        return sourceItems.length;
      });
    }
    final sourceLabels = sourceItems.map((entry) => entry.$2.label).toSet();
    final extraTitles =
        evidence
            .map((item) => item.title)
            .where((title) => !sourceLabels.contains(title))
            .toSet();
    final colors = Theme.of(context).colorScheme;
    final style = AppTypography.bodyMedium(
      context,
    ).copyWith(color: colors.onSurfaceVariant, height: 1.4);
    final valueStyle = AppTypography.bodyLarge(context).copyWith(height: 1.4);
    final linkStyle = TextButton.styleFrom(
      foregroundColor: colors.onSurface,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
      alignment: Alignment.centerLeft,
    );

    Iterable<int> refs(List<int> indices, [List<int> fallback = const []]) =>
        (indices.isEmpty ? fallback : indices)
            .map((index) => sourceNumbers[index])
            .whereType<int>()
            .toSet();

    Widget sourceMarker(Iterable<int> refs) => Text(
      '[${refs.join(', ')}]',
      style: style,
      semanticsLabel: 'Номера источников: ${refs.join(', ')}',
    );

    Widget field(AiAssistantField field, [List<int> fallback = const []]) {
      final fieldRefs = refs(field.sourceRefs, fallback);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(field.label, style: style),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(field.value, style: valueStyle),
                if (fieldRefs.isNotEmpty) sourceMarker(fieldRefs),
              ],
            ),
          ],
        ),
      );
    }

    Widget table(AiAssistantTableBlock block) {
      final hasDetails = block.rows.any((row) => row.details != null);
      final hasRefs = block.rows.any(
        (row) => refs(row.sourceRefs, block.sourceRefs).isNotEmpty,
      );
      Widget cell(String text) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 200),
        child: Text(text, style: AppTypography.bodyMedium(context)),
      );
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          horizontalMargin: 0,
          columnSpacing: 18,
          dataRowMaxHeight: double.infinity,
          columns: [
            for (final column in block.columns) DataColumn(label: cell(column)),
            if (hasDetails) const DataColumn(label: Text('Примечание')),
            if (hasRefs) const DataColumn(label: Text('№ источника')),
          ],
          rows: [
            for (final row in block.rows)
              DataRow(
                cells: [
                  for (final value in row.cells) DataCell(cell(value)),
                  if (hasDetails) DataCell(cell(row.details ?? '')),
                  if (hasRefs)
                    DataCell(
                      refs(row.sourceRefs, block.sourceRefs).isEmpty
                          ? const SizedBox.shrink()
                          : sourceMarker(
                            refs(row.sourceRefs, block.sourceRefs),
                          ),
                    ),
                ],
              ),
          ],
        ),
      );
    }

    Widget visual(AiAssistantVisualBlock block) => switch (block) {
      AiAssistantFactsBlock() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in block.fields) field(item, block.sourceRefs),
        ],
      ),
      AiAssistantListBlock() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, item) in block.items.indexed) ...[
            if (index > 0) const Divider(),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(item.title, style: valueStyle),
                if (refs(item.sourceRefs, block.sourceRefs).isNotEmpty)
                  sourceMarker(refs(item.sourceRefs, block.sourceRefs)),
              ],
            ),
            if (item.status case final status?) Text(status, style: style),
            if (item.details case final details?)
              Text(details, style: AppTypography.bodyMedium(context)),
            for (final itemField in item.fields) field(itemField),
          ],
        ],
      ),
      AiAssistantTableBlock() => table(block),
    };

    Widget source(int index, AiAssistantPublishedSource source) {
      final label = '[${sourceNumbers[index]}] ${source.label}';
      final article = source.article;
      final readAt = source.fetchedAt;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (article != null && canOpenArticle)
            TextButton.icon(
              style: linkStyle,
              onPressed: () => onOpenArticle(article),
              icon: const Icon(Icons.menu_book_outlined, size: 16),
              label: Text(label),
            )
          else if (source.documentPreview && canOpenDocument)
            TextButton.icon(
              style: linkStyle,
              onPressed: () => onOpenDocument(index, source),
              icon: const Icon(Icons.description_outlined, size: 16),
              label: Text(label),
            )
          else
            Text(label, style: style),
          if (readAt != null)
            Text(
              MaterialLocalizations.of(context).formatCompactDate(readAt),
              style: style,
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final block in presentation.blocks)
          Padding(
            key: ValueKey(block.id),
            padding: const EdgeInsets.only(top: 10),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: visual(block),
            ),
          ),
        if (sourceItems.isNotEmpty || extraTitles.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Источники',
                  style: style.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                for (final (index, item) in sourceItems) source(index, item),
                for (final title in extraTitles) Text(title, style: style),
              ],
            ),
          ),
      ],
    );
  }
}
