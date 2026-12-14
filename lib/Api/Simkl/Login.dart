import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/svg.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../Functions/Function.dart';
import '../../Widgets/CustomBottomDialog.dart';
import 'Simkl.dart';
import 'SimklStrings.dart';

CustomBottomDialog login(BuildContext context) {
  return CustomBottomDialog(
    title: 'Login to Simkl',
    viewList: [
      const SizedBox(height: 8),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 20),
        child: Text(
          'Sign in with a one-time Simkl PIN (recommended across all platforms) or paste an access token.',
          textAlign: TextAlign.center,
          style: TextStyle(fontFamily: 'Poppins', fontSize: 12),
        ),
      ),
      const SizedBox(height: 16),
      _buildLoginButton(
        context,
        onPressed: () {
          Navigator.pop(context);
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (_) => const _SimklPinLoginDialog(),
          );
        },
        icon: 'assets/svg/simkl.svg',
        label: 'Login with Simkl PIN',
      ),
      if (SimklStrings.clientSecret.isNotEmpty) ...[
        const SizedBox(height: 12),
        _buildLoginButton(
          context,
          onPressed: () => _loginWithBrowserOAuth(context),
          icon: 'assets/svg/simkl.svg',
          label: 'Login from Browser',
        ),
      ],
      const SizedBox(height: 12),
      TextButton.icon(
        onPressed: () {
          Navigator.pop(context);
          _showManualTokenDialog(context);
        },
        icon: const Icon(Icons.key_rounded, size: 18),
        label: const Text('Use Access Token'),
      ),
      const SizedBox(height: 16),
    ],
  );
}

Future<void> _loginWithBrowserOAuth(BuildContext context) async {
  try {
    Navigator.pop(context);
    final authUrl =
        'https://simkl.com/oauth/authorize?response_type=code'
        '&client_id=${SimklStrings.clientId}'
        '&redirect_uri=${Uri.encodeComponent('weebverse://simkl')}';

    final callback = await FlutterWebAuth2.authenticate(
      options: const FlutterWebAuth2Options(
        windowName: 'WeebVerse',
        useWebview: true,
      ),
      url: authUrl,
      callbackUrlScheme: 'weebverse',
    );
    final code = Uri.parse(callback).queryParameters['code'];
    if (code == null || code.isEmpty) {
      snackString('Simkl authorization cancelled');
      return;
    }

    snackString('Getting Simkl token...');
    final res = await http.post(
      Uri.parse('${SimklStrings.apiBase}/oauth/token'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'code': code,
        'client_id': SimklStrings.clientId,
        'client_secret': SimklStrings.clientSecret,
        'redirect_uri': 'weebverse://simkl',
        'grant_type': 'authorization_code',
      }),
    );
    if (res.statusCode == 200) {
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final token = decoded['access_token']?.toString() ?? '';
      if (token.isNotEmpty) {
        await Simkl.saveToken(token);
        snackString('Logged in to Simkl!');
        return;
      }
    }
    snackString('Simkl login failed (${res.statusCode})');
  } catch (e) {
    snackString('Simkl login failed: $e');
  }
}

void _showManualTokenDialog(BuildContext context) {
  final controller = TextEditingController();
  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Enter Simkl Access Token'),
      content: TextField(
        controller: controller,
        decoration: const InputDecoration(
          hintText: 'Paste Bearer access token',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () async {
            final value = controller.text.trim();
            Navigator.pop(ctx);
            if (value.isNotEmpty) {
              await Simkl.saveToken(value);
              if (Simkl.token.value.isNotEmpty) {
                snackString('Logged in to Simkl!');
              }
            }
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

class _SimklPinLoginDialog extends StatefulWidget {
  const _SimklPinLoginDialog();

  @override
  State<_SimklPinLoginDialog> createState() => _SimklPinLoginDialogState();
}

class _SimklPinLoginDialogState extends State<_SimklPinLoginDialog> {
  String? _userCode;
  String? _verificationUrl;
  String? _error;
  bool _loading = true;
  bool _cancelled = false;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _requestPin();
  }

  @override
  void dispose() {
    _cancelled = true;
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _requestPin() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await http
          .get(
            Uri.parse(
              '${SimklStrings.apiBase}/oauth/pin?client_id=${SimklStrings.clientId}',
            ),
            headers: {
              'Content-Type': 'application/json',
              'simkl-api-key': SimklStrings.clientId,
            },
          )
          .timeout(const Duration(seconds: 15));

      if (!mounted || _cancelled) return;
      if (res.statusCode != 200) {
        setState(() {
          _loading = false;
          _error = 'Simkl PIN request failed (${res.statusCode})';
        });
        return;
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final code = data['user_code']?.toString();
      final url =
          data['verification_url']?.toString() ?? 'https://simkl.com/pin';
      final intervalSec = (data['interval'] as num?)?.toInt() ?? 5;

      if (code == null || code.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'Invalid PIN response from Simkl';
        });
        return;
      }

      setState(() {
        _userCode = code;
        _verificationUrl = url;
        _loading = false;
      });

      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        Duration(seconds: intervalSec.clamp(3, 15)),
        (_) => _pollStatus(),
      );
    } catch (e) {
      if (!mounted || _cancelled) return;
      setState(() {
        _loading = false;
        _error = 'Connection error: $e';
      });
    }
  }

  Future<void> _pollStatus() async {
    final code = _userCode;
    if (code == null || _cancelled) return;
    try {
      final res = await http
          .get(
            Uri.parse(
              '${SimklStrings.apiBase}/oauth/pin/$code?client_id=${SimklStrings.clientId}',
            ),
            headers: {
              'Content-Type': 'application/json',
              'simkl-api-key': SimklStrings.clientId,
            },
          )
          .timeout(const Duration(seconds: 10));

      if (!mounted || _cancelled || res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['result']?.toString().toUpperCase() == 'OK') {
        final token = data['access_token']?.toString() ?? '';
        if (token.isNotEmpty) {
          _pollTimer?.cancel();
          _cancelled = true;
          await Simkl.saveToken(token);
          if (mounted) {
            Navigator.pop(context);
            snackString('Logged in to Simkl!');
          }
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final targetUrl = _userCode != null && _verificationUrl != null
        ? '$_verificationUrl/$_userCode'
        : 'https://simkl.com/pin';

    return AlertDialog(
      title: const Text(
        'Simkl Device PIN',
        style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.bold),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            )
          else if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: theme.error),
              textAlign: TextAlign.center,
            )
          else ...[
            Text(
              '1. Open Simkl and authorize this PIN:',
              style: Theme.of(context).textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                if (_userCode != null) {
                  Clipboard.setData(ClipboardData(text: _userCode!));
                  snackString('Copied PIN $_userCode');
                }
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(
                  color: theme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.primary.withOpacity(0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _userCode ?? '',
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 3,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(Icons.copy_rounded, size: 18, color: theme.primary),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(targetUrl),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Open Simkl Verification'),
            ),
            const SizedBox(height: 12),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
                Text(
                  'Waiting for authorization...',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        if (_error != null)
          TextButton(
            onPressed: _requestPin,
            child: const Text('Retry'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

Widget _buildLoginButton(
  BuildContext context, {
  required VoidCallback onPressed,
  required String icon,
  required String label,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        onPressed: onPressed,
        icon: SvgPicture.asset(icon, width: 22, height: 22),
        label: Text(
          label,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}
