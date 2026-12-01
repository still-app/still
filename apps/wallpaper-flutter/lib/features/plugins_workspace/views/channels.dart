import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/plugin_updates.dart';
import '../../../widgets/still_form_action.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';

class PluginChannels extends StatefulWidget {
  const PluginChannels({super.key, required this.controller});
  final PluginsWorkspaceController controller;
  @override
  State<PluginChannels> createState() => _PluginChannelsState();
}

class _PluginChannelsState extends State<PluginChannels> {
  late final _url = TextEditingController(text: widget.controller.channelDraft);
  String? _error;
  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.controller;
    final updates = owner.updates;
    final enabled = !owner.busy;
    final l10n = context.l10n;
    return ExpansionTile(
      key: const ValueKey('plugin-update-channels'),
      tilePadding: EdgeInsets.zero,
      title: Text(l10n.pluginAutoUpdates),
      subtitle: Text(l10n.pluginChannelsHint),
      children: [
        StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.pluginAutoUpdateEnabled),
          value: updates.automatic,
          onChanged: enabled
              ? (value) => owner.configureUpdates(enabled: value)
              : null,
        ),
        for (var index = 0; index < updates.channels.length; index++)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: SelectableText(updates.channels[index]),
            leading: Text('${index + 1}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: l10n.pluginChannelMoveUp,
                  onPressed: enabled && index > 0
                      ? () {
                          final channels = updates.channels.toList();
                          final previous = channels[index - 1];
                          channels[index - 1] = channels[index];
                          channels[index] = previous;
                          owner.configureUpdates(channels: channels);
                        }
                      : null,
                  icon: const Icon(Icons.arrow_upward, size: 18),
                ),
                IconButton(
                  tooltip: l10n.sourceRemove,
                  onPressed: enabled
                      ? () => owner.configureUpdates(
                          channels: updates.channels.toList()..removeAt(index),
                        )
                      : null,
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ),
        if (updates.channels.isEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(l10n.pluginChannelsEmpty),
          ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('plugin-channel-url'),
                controller: _url,
                onChanged: (value) => widget.controller.channelDraft = value,
                enabled: enabled,
                decoration: InputDecoration(
                  labelText: l10n.pluginChannelUrl,
                  hintText: 'https://…/catalog.json',
                  errorText: _error,
                ),
              ),
            ),
            const SizedBox(width: 12),
            StillFormAction(
              child: TextButton(
                key: const ValueKey('subscribe-plugin-channel'),
                onPressed: enabled
                    ? () async {
                        try {
                          final channel = normalizeChannel(_url.text)
                              .toString();
                          setState(() => _error = null);
                          final saved = await owner.configureUpdates(
                            channels: [...updates.channels, channel],
                          );
                          if (mounted && saved) {
                            owner.channelDraft = '';
                            _url.clear();
                          }
                        } catch (_) {
                          if (mounted)
                            setState(() => _error = l10n.pluginChannelInvalid);
                        }
                      }
                    : null,
                child: Text(l10n.pluginChannelSubscribe),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                updates.waitingForWifi
                    ? l10n.downloadWaitingForWifi
                    : updates.lastCheck == null
                    ? l10n.pluginNeverChecked
                    : l10n.pluginLastChecked(
                        updates.lastCheck!
                            .toLocal()
                            .toString()
                            .split('.')
                            .first,
                      ),
              ),
            ),
            TextButton.icon(
              onPressed: enabled ? () => owner.checkUpdates(force: true) : null,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(l10n.pluginCheckUpdates),
            ),
          ],
        ),
        if (updates.issues.isNotEmpty)
          ExpansionTile(
            title: Text(l10n.pluginUpdateIssues),
            children: [SelectableText(updates.issues.join('\n'))],
          ),
        const SizedBox(height: 24),
      ],
    );
  }
}
