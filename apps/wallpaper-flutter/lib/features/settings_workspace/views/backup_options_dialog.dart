import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/still_glass_dialog.dart';

typedef BackupOptions = ({bool includeCredentials, String? password});

Future<BackupOptions?> showBackupOptions(BuildContext context) =>
    showStillDialog<BackupOptions>(
      context: context,
      builder: (_) => const _BackupOptionsDialog(),
    );

class _BackupOptionsDialog extends StatefulWidget {
  const _BackupOptionsDialog();
  @override
  State<_BackupOptionsDialog> createState() => _BackupOptionsDialogState();
}

class _BackupOptionsDialogState extends State<_BackupOptionsDialog> {
  final _form = GlobalKey<FormState>();
  bool _includeCredentials = false;
  String _password = '';
  String _confirmation = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return StillGlassDialog(
      title: l10n.createBackup,
      subtitle: l10n.backupPrivacyHint,
      maxWidth: 440,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.backupIncludeCredentials),
              value: _includeCredentials,
              onChanged: (value) =>
                  setState(() => _includeCredentials = value ?? false),
            ),
            TextFormField(
              key: const ValueKey('backup-password'),
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: l10n.backupPassword,
                helperText: l10n.backupPasswordHint,
              ),
              onChanged: (value) => _password = value,
              validator: (_) =>
                  (_includeCredentials || _password.isNotEmpty) &&
                      _password.length < 12
                  ? l10n.backupPasswordMinimum
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: l10n.backupConfirmPassword,
              ),
              onChanged: (value) => _confirmation = value,
              validator: (_) => _password != _confirmation
                  ? l10n.backupPasswordMismatch
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('confirm-create-backup'),
          onPressed: () {
            if (_form.currentState!.validate())
              Navigator.pop(context, (
                includeCredentials: _includeCredentials,
                password: _password.isEmpty ? null : _password,
              ));
          },
          child: Text(l10n.createBackup),
        ),
      ],
    );
  }
}
