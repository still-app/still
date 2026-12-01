import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';

Future<bool> showPasswordAuthDialog(
  BuildContext context,
  AccountWorkspaceController controller,
) async {
  final result = await showStillDialog<bool>(
    context: context,
    builder: (context) => _PasswordAuthDialog(controller: controller),
  );
  return result == true;
}

class _PasswordAuthDialog extends StatefulWidget {
  const _PasswordAuthDialog({required this.controller});

  final AccountWorkspaceController controller;

  @override
  State<_PasswordAuthDialog> createState() => _PasswordAuthDialogState();
}

class _PasswordAuthDialogState extends State<_PasswordAuthDialog> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _displayNameController = TextEditingController();
  final _inviteCodeController = TextEditingController();
  bool _registerMode = false;
  bool _obscurePassword = true;
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _displayNameController.dispose();
    _inviteCodeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final info = widget.controller.serverInfo;
    final allowRegister = info?.registrationEnabled ?? true;
    final requireInvite = info?.inviteCodeRequired ?? false;
    final busy =
        _submitting ||
        widget.controller.syncBusy ||
        !widget.controller.accepting;
    if (!allowRegister && _registerMode) {
      _registerMode = false;
    }

    return StillGlassDialog(
      title: _registerMode
          ? l10n.authCreateSelfHostedAccount
          : l10n.authSignInSelfHostedServer,
      maxWidth: 440,
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (allowRegister) ...[
              SegmentedButton<bool>(
                key: const ValueKey('password-auth-mode-toggle'),
                segments: [
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(l10n.authTabSignIn),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    label: Text(l10n.authTabRegister),
                  ),
                ],
                selected: {_registerMode},
                onSelectionChanged: busy
                    ? null
                    : (selection) => setState(() {
                        _registerMode = selection.first;
                        _errorText = null;
                      }),
              ),
              const SizedBox(height: 16),
            ],
            TextFormField(
              key: const ValueKey('password-auth-email'),
              controller: _emailController,
              enabled: !busy,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                labelText: l10n.authEmailLabel,
                hintText: 'you@example.com',
              ),
              validator: (value) {
                final email = value?.trim() ?? '';
                if (email.isEmpty ||
                    !email.contains('@') ||
                    !email.split('@').last.contains('.')) {
                  return l10n.authEmailInvalid;
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('password-auth-password'),
              controller: _passwordController,
              enabled: !busy,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: l10n.authPasswordLabel,
                helperText: _registerMode ? l10n.authPasswordHelperMin8 : null,
                suffixIcon: IconButton(
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
              validator: (value) {
                final password = value ?? '';
                if (password.isEmpty) {
                  return l10n.authPasswordRequired;
                }
                if (_registerMode && password.length < 8) {
                  return l10n.authPasswordMin8Error;
                }
                return null;
              },
              onFieldSubmitted: (_) {
                if (!busy) _submit();
              },
            ),
            if (_registerMode) ...[
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('password-auth-display-name'),
                controller: _displayNameController,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: l10n.authDisplayNameOptional,
                ),
              ),
              if (requireInvite) ...[
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('password-auth-invite-code'),
                  controller: _inviteCodeController,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: l10n.authInviteCodeLabel,
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return l10n.authInviteCodeRequired;
                    }
                    return null;
                  },
                ),
              ],
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 12),
              Text(
                _errorText!,
                key: const ValueKey('password-auth-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('password-auth-submit'),
          onPressed: busy ? null : _submit,
          child: _submitting
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  _registerMode ? l10n.authCreateAndSignIn : l10n.authTabSignIn,
                ),
        ),
      ],
    );
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final success = _registerMode
        ? await widget.controller.registerWithPassword(
            email: email,
            password: password,
            inviteCode: _inviteCodeController.text.trim(),
            displayName: _displayNameController.text.trim(),
          )
        : await widget.controller.signInWithPassword(
            email: email,
            password: password,
          );
    if (!mounted) return;
    if (success) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _submitting = false;
      _errorText = _formatAuthError(widget.controller.syncError);
    });
  }

  String _formatAuthError(String? code) {
    final l10n = context.l10n;
    return switch (code?.split(':').first) {
      'invalid_credentials' => l10n.authErrorInvalidCredentials,
      'email_already_registered' => l10n.authErrorEmailExists,
      'invalid_invite_code' => l10n.authErrorInvalidInvite,
      'registration_disabled' => l10n.authErrorRegistrationDisabled,
      'rate_limited' => l10n.authErrorRateLimited,
      _ => l10n.authErrorGeneric,
    };
  }
}
