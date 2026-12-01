import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';

/// Host context supplies identities and labels; the schema supplies bounds.
/// Values for filtered, disabled or removed items are deliberately retained.
class PluginNumberCollection extends StatefulWidget {
  const PluginNumberCollection({
    super.key,
    required this.items,
    required this.values,
    required this.minimum,
    required this.maximum,
    required this.defaultValue,
    required this.enabled,
    required this.label,
    required this.onChanged,
    this.hint,
  });
  final List<Map<String, Object?>> items;
  final Map<String, Object?> values;
  final int minimum, maximum, defaultValue;
  final bool enabled;
  final String label;
  final String? hint;
  final ValueChanged<Map<String, Object?>> onChanged;
  @override
  State<PluginNumberCollection> createState() => _PluginNumberCollectionState();
}

class _PluginNumberCollectionState extends State<PluginNumberCollection> {
  String _query = '';
  int _limit = 50;

  @override
  void didUpdateWidget(covariant PluginNumberCollection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.label != widget.label) {
      _query = '';
      _limit = 50;
    }
  }

  void _set(String id, int value) => widget.onChanged({
    ...widget.values,
    id: value.clamp(widget.minimum, widget.maximum),
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final query = _query.trim().toLowerCase();
    final filtered = widget.items.where((item) {
      final name = item['label'] as String? ?? '';
      return query.isEmpty || name.toLowerCase().contains(query);
    }).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.label, style: Theme.of(context).textTheme.titleSmall),
        if (widget.hint?.isNotEmpty == true) ...[
          const SizedBox(height: 6),
          Text(widget.hint!, style: Theme.of(context).textTheme.bodySmall),
        ],
        if (widget.items.length > 8) ...[
          const SizedBox(height: 12),
          TextField(
            decoration: InputDecoration(
              labelText: l10n.collectionFindSource,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (value) => setState(() {
              _query = value;
              _limit = 50;
            }),
          ),
        ],
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              widget.items.isEmpty
                  ? l10n.collectionEmptySources
                  : l10n.collectionNoMatchingSources,
            ),
          ),
        for (final item in filtered.take(_limit))
          if (item['id'] case final String id) _row(context, item, id),
        if (filtered.length > _limit)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => setState(() => _limit += 50),
              child: Text(l10n.collectionShowMore(filtered.length - _limit)),
            ),
          ),
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, Object?> item, String id) {
    final l10n = context.l10n;
    final raw = widget.values[id];
    final value = (raw is num ? raw.toInt() : widget.defaultValue).clamp(
      widget.minimum,
      widget.maximum,
    );
    final active = item['enabled'] != false;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item['label'] as String? ?? l10n.collectionUnnamedSource,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (!active)
          Text(
            l10n.collectionDisabledKept,
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
    final smallRange = widget.maximum - widget.minimum <= 100;
    final input = smallRange
        ? Row(
            children: [
              Expanded(
                child: Slider(
                  value: value.toDouble(),
                  min: widget.minimum.toDouble(),
                  max: widget.maximum.toDouble(),
                  divisions: widget.maximum > widget.minimum
                      ? widget.maximum - widget.minimum
                      : null,
                  label: '$value',
                  onChanged: widget.enabled && widget.maximum > widget.minimum
                      ? (next) => _set(id, next.round())
                      : null,
                ),
              ),
              SizedBox(
                width: 36,
                child: Text('$value', textAlign: TextAlign.end),
              ),
            ],
          )
        : _CollectionNumberInput(
            key: ValueKey(id),
            value: value,
            minimum: widget.minimum,
            maximum: widget.maximum,
            enabled: widget.enabled,
            onCommit: (value) => _set(id, value),
          );
    return Padding(
      key: ValueKey('collection-number-$id'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 440) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [title, const SizedBox(height: 4), input],
            );
          }
          return Row(
            children: [
              Expanded(flex: 2, child: title),
              const SizedBox(width: 16),
              Expanded(flex: 3, child: input),
            ],
          );
        },
      ),
    );
  }
}

class _CollectionNumberInput extends StatefulWidget {
  const _CollectionNumberInput({
    super.key,
    required this.value,
    required this.minimum,
    required this.maximum,
    required this.enabled,
    required this.onCommit,
  });
  final int value, minimum, maximum;
  final bool enabled;
  final ValueChanged<int> onCommit;
  @override
  State<_CollectionNumberInput> createState() => _CollectionNumberInputState();
}

class _CollectionNumberInputState extends State<_CollectionNumberInput> {
  late final _controller = TextEditingController(text: '${widget.value}');
  final _focus = FocusNode();
  String? _error;
  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _commit();
  }

  void _commit() {
    final value = int.tryParse(_controller.text.trim());
    if (value == null || value < widget.minimum || value > widget.maximum) {
      setState(
        () => _error = context.l10n.collectionIntegerRangeError(
          widget.minimum,
          widget.maximum,
        ),
      );
      return;
    }
    setState(() => _error = null);
    if (widget.enabled && value != widget.value) widget.onCommit(value);
  }

  @override
  void didUpdateWidget(covariant _CollectionNumberInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && widget.value != oldWidget.value) {
      _controller.text = '${widget.value}';
      _error = null;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _controller,
    focusNode: _focus,
    enabled: widget.enabled,
    keyboardType: const TextInputType.numberWithOptions(signed: true),
    decoration: InputDecoration(
      errorText: _error,
      helperText: '${widget.minimum}–${widget.maximum}',
    ),
    onSubmitted: (_) => _commit(),
  );
}
