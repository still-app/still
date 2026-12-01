import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/command_driver_configuration_service.dart';
import '../services/window_control.dart';
import '../theme/still_design_system.dart';
import 'still_form_action.dart';
import 'still_glass_switch.dart';

class CommandDriverConfigurationPanel extends StatefulWidget {
  const CommandDriverConfigurationPanel({
    super.key,
    required this.service,
    required this.onSave,
    required this.onTest,
    this.enabled = true,
  });
  final CommandDriverConfigurationService service;
  final Future<void> Function(Map<String, Object?> configuration) onSave;
  final Future<DriverCommandTestResult> Function(
    Map<String, Object?> configuration,
  )
  onTest;
  final bool enabled;

  @override
  State<CommandDriverConfigurationPanel> createState() =>
      _CommandDriverConfigurationPanelState();
}

class _CommandDriverConfigurationPanelState
    extends State<CommandDriverConfigurationPanel> {
  Map<String, Object?>? _draft;
  List<DriverCommandTemplate> _templates = [];
  bool _busy = false, _dirty = false, _confirmed = false;
  String? _error, _notice;
  DriverCommandTestResult? _testResult;
  int _generation = 0;
  int _request = 0;

  bool get _editable => widget.enabled && !_busy;
  bool get _custom => _draft?['mode'] == 'command';
  Map<String, Object?> get _command =>
      (_draft!['command']! as Map).cast<String, Object?>();
  Map<String, Object?>? get _query =>
      (_draft!['query'] as Map?)?.cast<String, Object?>();

  static Map<String, Object?> _emptyCommand() => {
    'executable': '',
    'arguments': <String>['{image}'],
    'timeoutSeconds': 10,
    'perDisplay': false,
    'placements': <String>['fill'],
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CommandDriverConfigurationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    final service = widget.service;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final draft = CommandDriverConfigurationService.copy(
        await service.load(),
      );
      final templates = await service.loadTemplates();
      draft['command'] ??= _emptyCommand();
      if (!mounted || request != _request) return;
      setState(() {
        _draft = draft;
        _templates = templates;
        _dirty = false;
        _confirmed = draft['mode'] == 'command';
        _testResult = null;
        _notice = null;
        _generation++;
      });
    } catch (error) {
      if (mounted && request == _request) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  void _edit(VoidCallback action, {bool rebuildFields = false}) {
    setState(() {
      action();
      _dirty = true;
      _confirmed = false;
      _error = null;
      _notice = null;
      _testResult = null;
      if (rebuildFields) _generation++;
    });
  }

  Future<void> _save({bool reset = false}) async {
    final service = widget.service;
    final request = _request;
    final draft = reset
        ? <String, Object?>{'schemaVersion': 1, 'mode': 'auto'}
        : CommandDriverConfigurationService.copy(_draft!);
    try {
      CommandDriverConfigurationService.validate(draft);
    } catch (error) {
      setState(() => _error = error.toString());
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave(draft);
      if (!mounted || request != _request || service != widget.service) return;
      await _load();
      if (mounted && service == widget.service) {
        setState(() {
          _notice = context.l10n.driverCommandConfigSaved;
        });
      }
    } catch (error) {
      if (mounted && request == _request)
        setState(() => _error = error.toString());
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    final request = _request;
    final draft = CommandDriverConfigurationService.copy(_draft!);
    try {
      CommandDriverConfigurationService.validate(draft);
    } catch (error) {
      setState(() => _error = error.toString());
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _testResult = null;
    });
    try {
      final result = await widget.onTest(draft);
      if (mounted && request == _request) setState(() => _testResult = result);
    } catch (error) {
      if (mounted && request == _request)
        setState(() => _error = error.toString());
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Future<void> _chooseProgram(bool query) async {
    final request = _request;
    String? path;
    try {
      path = await WindowControl.pickFile(
        title: context.l10n.driverCommandChooseExecutable,
      );
    } catch (error) {
      if (mounted && request == _request)
        setState(() => _error = error.toString());
      return;
    }
    if (path == null || !mounted || request != _request) return;
    _edit(() {
      if (query) {
        _draft!['query'] = {..._query!, 'executable': path};
      } else {
        _draft!['command'] = {..._command, 'executable': path};
      }
    }, rebuildFields: true);
  }

  Widget _programFields({required bool query}) {
    final l10n = context.l10n;
    final command = query ? _query! : _command;
    final prefix = query ? 'query' : 'wallpaper';
    void update(String field, Object? value) => _edit(() {
      final latest = query ? _query! : _command;
      _draft![query ? 'query' : 'command'] = {...latest, field: value};
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                key: ValueKey('$prefix-program-$_generation'),
                initialValue: command['executable'] as String? ?? '',
                enabled: _editable,
                decoration: InputDecoration(
                  labelText: l10n.driverCommandExecutableLabel,
                  hintText: '/usr/bin/feh',
                  helperText: l10n.driverCommandExecutableHelper,
                ),
                onChanged: (value) => update('executable', value),
              ),
            ),
            const SizedBox(width: 8),
            StillFormAction(
              child: IconButton(
                tooltip: l10n.driverCommandChooseProgram,
                onPressed: _editable ? () => _chooseProgram(query) : null,
                icon: const Icon(Icons.folder_open_outlined),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          l10n.driverCommandArgumentsTitle,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        _ArgumentRows(
          key: ValueKey('$prefix-arguments-$_generation'),
          values: (command['arguments'] as List? ?? const []).cast<String>(),
          enabled: _editable,
          addLabel: l10n.driverCommandAddArgument,
          removeLabel: l10n.driverCommandRemoveArgument,
          onChanged: (value) => update('arguments', value),
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: ValueKey('$prefix-timeout-$_generation'),
          initialValue: '${command['timeoutSeconds'] ?? 10}',
          enabled: _editable,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: l10n.driverCommandTimeoutLabel,
          ),
          onChanged: (value) =>
              update('timeoutSeconds', int.tryParse(value) ?? 0),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_draft == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) ...[
            Text(l10n.driverCommandLoadError),
            SelectableText(_error!),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _editable ? _load : null,
                  child: Text(l10n.driverCommandReload),
                ),
                TextButton(
                  onPressed: _editable ? () => _save(reset: true) : null,
                  child: Text(l10n.driverCommandRestoreAuto),
                ),
              ],
            ),
          ],
        ],
      );
    }
    final language = Localizations.localeOf(context).toLanguageTag();
    final canExecute = _editable && (!_custom || _confirmed);
    final selected = _draft!['template'] as String?;
    final selectedTemplate = _templates
        .where((t) => t.id == selected)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.driverCommandTitle,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(l10n.driverCommandIntro),
        StillGlassSwitchListTile(
          key: const ValueKey('driver-command-mode'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.driverCommandUseCustom),
          subtitle: Text(l10n.driverCommandUseCustomHint),
          value: _custom,
          onChanged: _editable
              ? (value) =>
                    _edit(() => _draft!['mode'] = value ? 'command' : 'auto')
              : null,
        ),
        if (_custom) ...[
          DropdownButtonFormField<String>(
            key: ValueKey('driver-command-template-$_generation'),
            initialValue: selectedTemplate?.id ?? 'custom',
            isExpanded: true,
            borderRadius: BorderRadius.zero,
            elevation: 0,
            decoration: InputDecoration(
              labelText: l10n.driverCommandStartTemplate,
            ),
            items: [
              DropdownMenuItem(
                value: 'custom',
                child: Text(l10n.driverCommandCustomProgram),
              ),
              for (final template in _templates)
                DropdownMenuItem(
                  value: template.id,
                  child: Text(template.name(language)),
                ),
            ],
            onChanged: !_editable
                ? null
                : (value) {
                    final template = _templates
                        .where((t) => t.id == value)
                        .firstOrNull;
                    _edit(() {
                      if (template != null) {
                        _draft = CommandDriverConfigurationService.copy(
                          template.configuration,
                        );
                      } else {
                        _draft!['template'] = 'custom';
                      }
                    }, rebuildFields: true);
                  },
          ),
          if (selectedTemplate != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(selectedTemplate.description(language)),
            ),
          const SizedBox(height: 20),
          _programFields(query: false),
          const SizedBox(height: 12),
          Text(
            l10n.driverCommandArgsHelp(
              '{image}',
              '{display}',
              '{placement}',
              '{{',
              '}}',
            ),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(l10n.driverCommandDisplaysAndQuery),
            children: [
              StillGlassSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.driverCommandPerDisplay),
                subtitle: Text(l10n.driverCommandPerDisplayHint('{display}')),
                value: _command['perDisplay'] == true,
                onChanged: _editable
                    ? (value) => _edit(
                        () => _draft!['command'] = {
                          ..._command,
                          'perDisplay': value,
                        },
                      )
                    : null,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(l10n.driverCommandPlacementsTitle),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final placement in [
                      'fill',
                      'fit',
                      'stretch',
                      'center',
                      'tile',
                    ])
                      FilterChip(
                        avatar: const SizedBox.square(dimension: 20),
                        avatarBorder: const StillSelectionMarkBorder(),
                        label: Text(placement),
                        selected: (_command['placements'] as List? ?? ['fill'])
                            .contains(placement),
                        onSelected: !_editable
                            ? null
                            : (value) => _edit(() {
                                final choices = [
                                  ...(_command['placements'] as List? ??
                                      ['fill']),
                                ];
                                value
                                    ? choices.add(placement)
                                    : choices.remove(placement);
                                _draft!['command'] = {
                                  ..._command,
                                  'placements': choices,
                                };
                              }),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              StillGlassSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.driverCommandQueryTitle),
                subtitle: Text(l10n.driverCommandQueryHint),
                value: _query != null,
                onChanged: !_editable
                    ? null
                    : (value) => _edit(() {
                        _draft!['query'] = value
                            ? <String, Object?>{
                                'executable': '',
                                'arguments': <String>[],
                                'timeoutSeconds': 10,
                                'format': 'path_map',
                              }
                            : null;
                      }, rebuildFields: true),
              ),
              if (_query != null) ...[
                _programFields(query: true),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  key: ValueKey('driver-query-format-$_generation'),
                  initialValue: _query!['format'] as String? ?? 'path_map',
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(
                    labelText: l10n.driverCommandQueryOutput,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'path_map',
                      child: Text(l10n.driverCommandQueryPathMap),
                    ),
                    DropdownMenuItem(
                      value: 'path',
                      child: Text(l10n.driverCommandQueryPath),
                    ),
                  ],
                  onChanged: !_editable
                      ? null
                      : (value) => _edit(
                          () =>
                              _draft!['query'] = {..._query!, 'format': value},
                        ),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  _command['perDisplay'] == true
                      ? '{"DP-1": "/path/wallpaper.png"}'
                      : '{"all": "/path/wallpaper.png"}',
                ),
              ],
              const SizedBox(height: 12),
              Text(l10n.driverCommandNoLockScreen),
            ],
          ),
          CheckboxListTile(
            key: const ValueKey('driver-command-confirm'),
            contentPadding: EdgeInsets.zero,
            value: _confirmed,
            onChanged: _editable
                ? (value) => setState(() => _confirmed = value ?? false)
                : null,
            title: Text(l10n.driverCommandConfirmTitle),
            subtitle: Text(l10n.driverCommandConfirmHint),
          ),
        ],
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            FilledButton(
              key: const ValueKey('save-driver-command'),
              onPressed: canExecute ? _save : null,
              child: Text(
                _custom
                    ? l10n.driverCommandSaveAndEnable
                    : l10n.driverCommandSaveAuto,
              ),
            ),
            OutlinedButton.icon(
              key: const ValueKey('test-driver-command'),
              onPressed: canExecute ? _test : null,
              icon: const Icon(Icons.wallpaper_outlined),
              label: Text(l10n.driverCommandTryCurrent),
            ),
            TextButton(
              onPressed: _editable ? _load : null,
              child: Text(
                _dirty
                    ? l10n.driverCommandDiscardReload
                    : l10n.driverCommandReload,
              ),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.driverCommandActionFailed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                SelectableText(_error!),
              ],
            ),
          ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_notice!),
          ),
        if (_testResult case final result?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.message,
                  style: TextStyle(
                    color: result.success
                        ? null
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
                if (result.elapsed != null)
                  Text('${result.elapsed!.inMilliseconds} ms'),
                if (result.success && !result.nativeStateVerified)
                  Text(l10n.driverCommandStateUnverified),
                if (result.details?.isNotEmpty == true)
                  SelectableText(result.details!),
              ],
            ),
          ),
      ],
    );
  }
}

class _ArgumentRows extends StatefulWidget {
  const _ArgumentRows({
    super.key,
    required this.values,
    required this.enabled,
    required this.addLabel,
    required this.removeLabel,
    required this.onChanged,
  });
  final List<String> values;
  final bool enabled;
  final String addLabel, removeLabel;
  final ValueChanged<List<String>> onChanged;
  @override
  State<_ArgumentRows> createState() => _ArgumentRowsState();
}

class _ArgumentRowsState extends State<_ArgumentRows> {
  late final List<TextEditingController> _controllers = [
    for (final value in widget.values) TextEditingController(text: value),
  ];
  void _changed() => widget.onChanged([
    for (final controller in _controllers) controller.text,
  ]);
  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var index = 0; index < _controllers.length; index++)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controllers[index],
                  enabled: widget.enabled,
                  decoration: InputDecoration(labelText: '${index + 1}'),
                  onChanged: (_) => _changed(),
                ),
              ),
              const SizedBox(width: 4),
              StillFormAction(
                child: IconButton(
                  tooltip: widget.removeLabel,
                  onPressed: !widget.enabled
                      ? null
                      : () {
                          setState(
                            () => _controllers.removeAt(index).dispose(),
                          );
                          _changed();
                        },
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ),
            ],
          ),
        ),
      TextButton.icon(
        onPressed: !widget.enabled || _controllers.length >= 64
            ? null
            : () {
                setState(() => _controllers.add(TextEditingController()));
                _changed();
              },
        icon: const Icon(Icons.add),
        label: Text(widget.addLabel),
      ),
    ],
  );
}
