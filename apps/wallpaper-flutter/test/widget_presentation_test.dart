import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/widgets_workspace/views/widget_card_renderer.dart';
import 'package:still_desktop/models/widget_plugin.dart';

void expectWholeInitialLines(WidgetTester tester) {
  var visibleLines = 0;
  for (final view in find.byType(SingleChildScrollView).evaluate()) {
    final finder = find.byWidget(view.widget);
    final viewport = tester.getRect(finder);
    for (final richText
        in find
            .descendant(of: finder, matching: find.byType(RichText))
            .evaluate()) {
      final paragraph = richText.renderObject! as RenderParagraph;
      final origin = paragraph.localToGlobal(Offset.zero);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: paragraph.text.toPlainText().length,
        ),
      );
      for (final box in boxes.map((box) => box.toRect().shift(origin))) {
        if (box.top >= viewport.bottom - .5 || box.bottom <= viewport.top + .5)
          continue;
        visibleLines++;
        expect(box.bottom, lessThanOrEqualTo(viewport.bottom + .5));
        expect(box.top, greaterThanOrEqualTo(viewport.top - .5));
      }
    }
  }
  expect(visibleLines, greaterThan(0));
}

void main() {
  for (final sample in [
    (
      label: 'narrow mixed story',
      width: 240.0,
      height: 230.0,
      scale: 1.0,
      rtl: false,
      spaced: false,
    ),
    (
      label: 'scaled mixed story',
      width: 360.0,
      height: 240.0,
      scale: 1.5,
      rtl: false,
      spaced: false,
    ),
    (
      label: 'RTL mixed story',
      width: 320.0,
      height: 220.0,
      scale: 1.0,
      rtl: true,
      spaced: false,
    ),
    (
      label: 'accessibility spacing and bold',
      width: 360.0,
      height: 280.0,
      scale: 1.0,
      rtl: false,
      spaced: true,
    ),
  ]) {
    testWidgets(
      '${sample.label} keeps complete initial lines in each reading region',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(sample.scale),
                boldText: sample.spaced,
                lineHeightScaleFactorOverride: sample.spaced ? 2.0 : null,
                letterSpacingOverride: sample.spaced ? 2.0 : null,
                wordSpacingOverride: sample.spaced ? 5.0 : null,
              ),
              child: Directionality(
                textDirection: sample.rtl
                    ? TextDirection.rtl
                    : TextDirection.ltr,
                child: Scaffold(
                  body: Center(
                    child: WidgetCardRenderer(
                      width: sample.width,
                      height: sample.height,
                      style: WidgetStyle(
                        fontSize: 20,
                        padding: 16,
                        alignment: sample.rtl ? 'right' : 'left',
                      ),
                      content: WidgetContentResult(
                        blocks: [
                          const WidgetBlock(
                            type: 'heading',
                            text: 'A moment of attention',
                          ),
                          const WidgetBlock(type: 'divider'),
                          WidgetBlock(
                            type: 'body',
                            text: List.filled(
                              25,
                              sample.rtl
                                  ? 'الفن والسماء 日本語与中文 lumière.'
                                  : 'Art and the sky 日本語与中文 lumière.',
                            ).join(' '),
                          ),
                          const WidgetBlock(
                            type: 'metadata',
                            label: 'Artist',
                            value: 'Studio',
                          ),
                          const WidgetBlock(
                            type: 'caption',
                            text: 'Public notebook and observations',
                          ),
                        ],
                        contentHash: sample.label,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expectWholeInitialLines(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'compact reading scrolls the complete body and credits together',
    (tester) async {
      final quote = List.filled(30, 'A long observation.').join(' ');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: WidgetCardRenderer(
                width: 360,
                height: 120,
                style: const WidgetStyle(fontSize: 24, padding: 20),
                content: WidgetContentResult(
                  blocks: [
                    WidgetBlock(
                      type: 'quote',
                      text: quote,
                      attribution: 'Reader',
                    ),
                    const WidgetBlock(type: 'caption', text: 'Notebook'),
                  ],
                  contentHash: 'compact',
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expectWholeInitialLines(tester);
      final state = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(state.position.maxScrollExtent, greaterThan(0));
      state.position.jumpTo(state.position.maxScrollExtent);
      await tester.pump();
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final credit = tester.getRect(find.text('Notebook'));
      expect(credit.top, greaterThanOrEqualTo(viewport.top - .5));
      expect(credit.bottom, lessThanOrEqualTo(viewport.bottom + .5));
      expect(find.text(quote), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'explicit quote line limit is honored while an unbounded card grows',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WidgetCardRenderer(
                width: 300,
                style: const WidgetStyle(),
                content: WidgetContentResult(
                  blocks: [
                    WidgetBlock(
                      type: 'quote',
                      text: List.filled(20, 'Observation.').join(' '),
                      maxLines: 2,
                    ),
                    const WidgetBlock(type: 'caption', text: 'Notebook'),
                  ],
                  contentHash: 'unbounded',
                ),
              ),
            ),
          ),
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.textContaining('Observation.'),
          matching: find.byType(RichText),
        ),
      );
      expect(paragraph.maxLines, 2);
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(find.text('Notebook'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets('reading viewport ends on a complete line at scale $scale', (
      tester,
    ) async {
      final quote = List.filled(
        25,
        'Art is attention: 日本語与中文, lumière and space.',
      ).join(' ');
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: WidgetCardRenderer(
                  width: 460,
                  height: 220,
                  style: const WidgetStyle(fontSize: 24, padding: 20),
                  content: WidgetContentResult(
                    blocks: [
                      WidgetBlock(
                        type: 'quote',
                        text: quote,
                        attribution: 'Reader',
                      ),
                      const WidgetBlock(type: 'caption', text: 'Notebook'),
                    ],
                    contentHash: 'whole-lines',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(quote), matching: find.byType(RichText)),
      );
      final viewport = tester.getRect(find.byType(SingleChildScrollView).first);
      final origin = paragraph.localToGlobal(Offset.zero);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: quote.length),
      );
      final visible = boxes
          .map((box) => box.toRect().shift(origin))
          .where(
            (box) =>
                box.top < viewport.bottom - .5 &&
                box.bottom > viewport.top + .5,
          )
          .toList();
      expect(visible, isNotEmpty);
      for (final box in visible) {
        expect(box.bottom, lessThanOrEqualTo(viewport.bottom + .5));
        expect(box.top, greaterThanOrEqualTo(viewport.top - .5));
      }
      expect(tester.takeException(), isNull);
    });
  }
  test('old stock appearance upgrades while custom typography survives', () {
    final old = <String, Object?>{
      'font_family': 'Georgia',
      'font_size': 15,
      'text_color': '#FFF4F6F8',
      'background_color': '#FF20252A',
      'background_opacity': .62,
      'border_width': 0,
      'padding': 22,
      'shadow_enabled': false,
    };
    final upgraded = WidgetStyle.fromJson(old);
    expect(upgraded.fontFamily, isEmpty);
    expect(upgraded.backgroundOpacity, .68);
    final custom = WidgetStyle.fromJson({
      ...old,
      'font_size': 23,
      'border_radius': 14,
      'alignment': 'right',
    });
    expect(custom.fontFamily, 'Georgia');
    expect(custom.fontSize, 23);
    expect(custom.borderRadius, 14);
    expect(custom.alignment, 'right');
  });

  for (final scale in [1.0, 2.0]) {
    for (final width in [320.0, 420.0]) {
      testWidgets('long reading keeps attribution visible at $width / $scale', (
        tester,
      ) async {
        final quote = List.filled(80, '不积跬步，无以至千里。').join();
        final content = WidgetContentResult(
          blocks: [
            WidgetBlock(type: 'quote', text: quote, attribution: '荀子'),
            const WidgetBlock(type: 'caption', text: '劝学 · 公版原文'),
          ],
          contentHash: 'long-reading',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: Center(
                  child: WidgetCardRenderer(
                    style: const WidgetStyle(),
                    content: content,
                    width: width,
                    height: 220,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(quote), findsOneWidget);
        final credit = find.text('— 荀子');
        final before = tester.getRect(credit);
        final card = tester.getRect(find.byType(WidgetCardRenderer));
        expect(before.top, greaterThanOrEqualTo(card.top));
        expect(before.bottom, lessThanOrEqualTo(card.bottom));
        final decorations = tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(WidgetCardRenderer),
            matching: find.byType(DecoratedBox),
          ),
        );
        expect(
          decorations
              .where((w) => w.decoration is BoxDecoration)
              .every((w) => (w.decoration as BoxDecoration).gradient == null),
          isTrue,
        );
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -80),
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(credit), before);
        expect(tester.takeException(), isNull);
      });
    }
  }
  testWidgets('small empty reading state scrolls without overflow', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: WidgetCardRenderer(
            style: WidgetStyle(),
            width: 180,
            height: 80,
            content: WidgetContentResult(
              blocks: [],
              emptyState: WidgetEmptyState(
                title: 'No entries',
                detail: 'Import a collection or add a subscription.',
              ),
              contentHash: 'empty',
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'extreme card sizes render without overflow and keep credits reachable',
    (tester) async {
      final quote = List.filled(18, 'A quiet moment on screen.').join(' ');
      for (final size in const [Size(120, 64), Size(960, 420)]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: WidgetCardRenderer(
                  width: size.width,
                  height: size.height,
                  style: const WidgetStyle(fontSize: 16, padding: 12),
                  content: WidgetContentResult(
                    blocks: [
                      WidgetBlock(
                        type: 'quote',
                        text: quote,
                        attribution: 'Author',
                      ),
                      const WidgetBlock(type: 'caption', text: 'Notebook'),
                    ],
                    contentHash: '${size.width}x${size.height}',
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        if (size.height >= 200) {
          expectWholeInitialLines(tester);
        } else {
          final scrollable = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(find.text('Notebook'), findsOneWidget);
        }
      }
    },
  );
}
