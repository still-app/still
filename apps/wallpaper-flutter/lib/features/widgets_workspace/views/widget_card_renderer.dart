import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../../models/widget_plugin.dart';
import '../../../theme/still_design_system.dart';

Color parseWidgetHexColor(String hex, {Color fallback = Colors.white}) {
  final value = hex.trim().replaceFirst('#', '');
  if (value.length != 6 && value.length != 8) return fallback;
  final parsed = int.tryParse(
    value.length == 6 ? 'FF$value' : value,
    radix: 16,
  );
  return parsed == null ? fallback : Color(parsed);
}

/// Flat translucent reading surface: no gradients or decorative quotation marks.
class WidgetCardRenderer extends StatelessWidget {
  const WidgetCardRenderer({
    super.key,
    required this.style,
    required this.content,
    this.width,
    this.height,
    this.enableBackdropBlur = true,
  });
  final WidgetStyle style;
  final WidgetContentResult? content;
  final double? width, height;
  final bool enableBackdropBlur;
  TextAlign get _align => switch (style.alignment) {
    'center' => TextAlign.center,
    'right' => TextAlign.right,
    _ => TextAlign.left,
  };
  CrossAxisAlignment get _cross => switch (style.alignment) {
    'center' => CrossAxisAlignment.center,
    'right' => CrossAxisAlignment.end,
    _ => CrossAxisAlignment.start,
  };

  @override
  Widget build(BuildContext context) {
    final ink = parseWidgetHexColor(style.textColor);
    final radius = BorderRadius.circular(style.borderRadius);
    final text = TextStyle(
      fontFamily: style.fontFamily.isEmpty ? null : style.fontFamily,
      fontFamilyFallback: StillTypography.sansFallback,
      fontSize: style.fontSize,
      color: ink,
      fontWeight: FontWeight.w400,
      fontStyle: FontStyle.normal,
      height: 1.5,
    );
    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: parseWidgetHexColor(style.backgroundColor)
            .withValues(alpha: style.backgroundOpacity.clamp(0, 1)),
        borderRadius: radius,
        border: style.borderWidth > 0
            ? Border.all(
                color: parseWidgetHexColor(style.borderColor),
                width: style.borderWidth,
              )
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.all(style.padding),
        child: _reading(text, ink),
      ),
    );
    if (style.glass && enableBackdropBlur) {
      surface = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: 22,
            sigmaY: 22,
            tileMode: TileMode.clamp,
          ),
          child: surface,
        ),
      );
    }
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: style.shadowEnabled
            ? [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: style.shadowOpacity.clamp(0, 1),
                  ),
                  blurRadius: style.shadowBlur,
                  offset: const Offset(0, 6),
                ),
              ]
            : const [],
      ),
      child: surface,
    );
  }

  Widget _reading(TextStyle text, Color ink) {
    final data = content;
    if (data == null) return const SizedBox.shrink();
    if (data.emptyState case final empty?) {
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: _cross,
          children: [
            Text(
              empty.title,
              textAlign: _align,
              style: text.copyWith(fontWeight: FontWeight.w500),
            ),
            if (empty.detail?.isNotEmpty == true) ...[
              const SizedBox(height: 8),
              Text(
                empty.detail!,
                textAlign: _align,
                style: text.copyWith(fontSize: style.fontSize * .88),
              ),
            ],
          ],
        ),
      );
    }
    final main = <WidgetBlock>[];
    final credits = <String>[];
    for (final block in data.blocks) {
      if (block.type == 'caption') {
        if (block.text?.isNotEmpty == true) credits.add(block.text!);
      } else if (block.type == 'metadata') {
        credits.add(
          [
            block.label,
            block.value,
          ].whereType<String>().where((v) => v.isNotEmpty).join(' · '),
        );
      } else {
        main.add(block);
        if (block.type == 'quote' && block.attribution?.isNotEmpty == true)
          credits.add('— ${block.attribution}');
      }
    }
    final story = _ReadingList(
      alignment: _align,
      crossAlignment: _cross,
      parts: [
        for (var i = 0; i < main.length; i++)
          _ReadingPart(
            text: main[i].type == 'divider' ? null : main[i].text ?? '',
            style: _blockStyle(main[i], text),
            gap: i > 0 ? 10 : 0,
            space: main[i].type == 'divider' ? 6 : 0,
            maxLines: main[i].maxLines,
          ),
      ],
    );
    final attribution = _ReadingList(
      alignment: _align,
      crossAlignment: _cross,
      parts: [
        for (var i = 0; i < credits.length; i++)
          _ReadingPart(
            text: credits[i],
            gap: i == 0 ? 14 : 4,
            maxLines: 2,
            style: text.copyWith(
              fontSize: style.fontSize * .82,
              height: 1.4,
              color: ink.withValues(alpha: ink.a * .92),
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight)
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: _cross,
            children: [story, if (credits.isNotEmpty) attribution],
          );
        // Keep all content reachable when there is no room for a complete body
        // line and a complete credit line in separate fixed reading regions.
        if (credits.isNotEmpty &&
            story.firstLineHeight(context, constraints.maxWidth) +
                    attribution.firstLineHeight(context, constraints.maxWidth) >
                constraints.maxHeight) {
          return _ReadingList(
            alignment: _align,
            crossAlignment: _cross,
            parts: [...story.parts, ...attribution.parts],
          );
        }
        return Column(
          crossAxisAlignment: _cross,
          children: [
            Expanded(child: story),
            if (credits.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * .55,
                ),
                child: attribution,
              ),
          ],
        );
      },
    );
  }

  TextStyle _blockStyle(WidgetBlock block, TextStyle text) =>
      switch (block.type) {
        'heading' => text.copyWith(
          fontSize: style.fontSize * 1.10,
          fontWeight: FontWeight.w600,
          height: 1.35,
        ),
        'quote' => text.copyWith(fontSize: style.fontSize * 1.12, height: 1.5),
        _ => text,
      };
}

class _ReadingPart {
  const _ReadingPart({
    required this.text,
    required this.style,
    this.maxLines,
    this.gap = 0,
    this.space = 0,
  });
  final String? text;
  final TextStyle style;
  final int? maxLines;
  final double gap, space;
}

/// Retains full scrolling text, with an initial viewport ending on a whole line.
class _ReadingList extends StatelessWidget {
  const _ReadingList({
    required this.parts,
    required this.alignment,
    required this.crossAlignment,
  });
  final List<_ReadingPart> parts;
  final TextAlign alignment;
  final CrossAxisAlignment crossAlignment;

  TextPainter _measure(BuildContext context, _ReadingPart part, double width) {
    final defaults = DefaultTextStyle.of(context);
    var effective = defaults.style.merge(part.style);
    if (MediaQuery.boldTextOf(context)) {
      effective = effective.copyWith(fontWeight: FontWeight.bold);
    }
    effective = effective.copyWith(
      height: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
      letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
      wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
    );
    return TextPainter(
      text: TextSpan(text: part.text, style: effective),
      textAlign: alignment,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: part.maxLines ?? defaults.maxLines,
      ellipsis: part.maxLines == null ? null : '…',
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    )..layout(maxWidth: width);
  }

  double firstLineHeight(BuildContext context, double width) {
    var top = 0.0;
    for (final part in parts) {
      top += part.gap + part.space;
      if (part.text == null || part.text!.isEmpty) continue;
      final painter = _measure(context, part, width);
      final lines = painter.computeLineMetrics();
      final height = lines.isEmpty
          ? 0.0
          : lines.first.baseline + lines.first.descent;
      painter.dispose();
      return top + height;
    }
    return top;
  }

  double _viewportHeight(BuildContext context, BoxConstraints constraints) {
    var top = 0.0, complete = 0.0;
    for (final part in parts) {
      top += part.gap + part.space;
      if (part.text == null) continue;
      final painter = _measure(context, part, constraints.maxWidth);
      for (final line in painter.computeLineMetrics()) {
        final bottom = top + line.baseline + line.descent;
        if (bottom <= constraints.maxHeight + .001) complete = bottom;
      }
      top += painter.height;
      painter.dispose();
      if (top > constraints.maxHeight) break;
      complete = top;
    }
    // If even one line cannot fit, keep the content accessible by scrolling.
    return complete > 0 ? complete : constraints.maxHeight;
  }

  @override
  Widget build(BuildContext context) {
    final reading = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: crossAlignment,
      children: [
        for (final part in parts) ...[
          if (part.gap > 0) SizedBox(height: part.gap),
          if (part.text == null)
            SizedBox(height: part.space)
          else
            Text(
              part.text!,
              textAlign: alignment,
              style: part.style,
              maxLines: part.maxLines,
              overflow: part.maxLines == null
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
            ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) return reading;
        return Align(
          alignment: Alignment.topLeft,
          heightFactor: 1,
          child: SizedBox(
            width: constraints.hasBoundedWidth ? constraints.maxWidth : null,
            height: _viewportHeight(context, constraints),
            child: SingleChildScrollView(child: reading),
          ),
        );
      },
    );
  }
}
