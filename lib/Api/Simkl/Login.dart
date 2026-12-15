import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/svg.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../Functions/Function.dart';
import '../../Preferences/PrefManager.dart';
import '../../Widgets/CustomBottomDialog.dart';
import 'Simkl.dart';
import 'SimklStrings.dart';

CustomBottomDialog login(BuildContext context) {
  final hasCustomApp = SimklStrings.hasWeebVerseApp;
  return CustomBottomDialog(
    title: 'Login to Simkl',
    viewList: [
      const SizedBox(height: 8),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 20),
        child: Text(
          'Sign in with a one-time Simkl PIN (works across all platforms), browser OAuth, or paste an access token.',
          textAlign: TextAlign.center,
          style: TextStyle(fontFamily: 'Poppins', fontSize: 12),
        ),
      ),
      if (!hasCustomApp) ...[
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Text(
            'Note: Default shared ID may show a third-party name on Simkl. Configure your own WeebVerse Simkl ID below to show "WeebVerse".',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
      const SizedBox(height: 16),
      if (SimklStrings.supportsBrowserOAuth) ...[
        _buildLoginButton(
          context,
          onPressed: () => _loginWithBrowserOAuth(context),
          icon: 'assets/svg/simkl.svg',
          label: 'Login from Browser',
        ),
        const SizedBox(height: 12),
      ],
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
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showManualTokenDialog(context);
            },
            icon: const Icon(Icons.key_rounded, size: 17),
            label: const Text('Use Access Token'),
          ),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showConfigureAppDialog(context);
            },
            icon: const Icon(Icons.tune_rounded, size: 17),
            label: const Text('WeebVerse Simkl App'),
          ),
        ],
      ),
      const SizedBox(height: 12),
    ],
  );
}

Future<void> _loginWithBrowserOAuth(BuildContext context) async {
  try {
    Navigator.pop(context);
    final authUrl =
        'https://simkl.com/oauth/authorize?response_type=code'
        '&client_id=${SimklStrings.clientId}'
        '&redirect_uri=${Uri.encodeComponent(SimklStrings.redirectUri)}';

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
        'redirect_uri': SimklStrings.redirectUri,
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

void _showConfigureAppDialog(BuildContext context) {
  final idController =
      TextEditingController(text: SimklStrings.customClientId);
  final secretController =
      TextEditingController(text: SimklStrings.customClientSecret);

  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text(
        'WeebVerse Simkl App Config',
        style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.bold),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Simkl displays the app name tied to the Client ID. To show "WeebVerse", create a free app on Simkl Developer Settings with Redirect URI:',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: () {
                Clipboard.setData(
                  const ClipboardData(text: SimklStrings.redirectUri),
                );
                snackString('Copied ${SimklStrings.redirectUri}');
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      SimklStrings.redirectUri,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                    SizedBox(width: 8),
                    Icon(Icons.copy_rounded, size: 15),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => launchUrl(
                Uri.parse('https://simkl.com/settings/developer/new/'),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('Open Simkl Developer Page'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: idController,
              decoration: const InputDecoration(
                labelText: 'Simkl Client ID',
                hintText: 'Paste your WeebVerse Client ID',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: secretController,
              decoration: const InputDecoration(
                labelText: 'Simkl Client Secret (optional, enables Browser OAuth)',
                hintText: 'Paste Client Secret (optional)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            saveData(PrefName.simklCustomClientId, '');
            saveData(PrefName.simklCustomClientSecret, '');
            Navigator.pop(ctx);
            snackString('Reset Simkl app config to default');
          },
          child: const Text('Reset'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            saveData(PrefName.simklCustomClientId, idController.text.trim());
            saveData(
              PrefName.simklCustomClientSecret,
              secretController.text.trim(),
            );
            Navigator.pop(ctx);
            snackString('Saved Simkl app config! You can now log in.');
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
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
              try {
                await Simkl.saveToken(value);
                snackString('Logged in to Simkl!');
              } catch (e) {
                snackString('Simkl login failed: $e');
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

class _SimklPinLoginDialogState extends State<_SimklPinLoginDialog>
    with WidgetsBindingObserver {
  String? _userCode;
  String? _verificationUrl;
  String? _error;
  String _statusMessage = 'Waiting for authorization...';
  bool _loading = true;
  bool _cancelled = false;
  bool _polling = false;
  int _pollIntervalSec = 5;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _requestPin();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelled = true;
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }
    if (state == AppLifecycleState.resumed &&
        !_cancelled &&
        _userCode != null) {
      unawaited(_pollStatus());
      if (_pollTimer == null || !_pollTimer!.isActive) {
        _pollTimer = Timer.periodic(
          Duration(seconds: _pollIntervalSec),
          (_) => _pollStatus(),
        );
      }
    }
  }

  Future<void> _requestPin() async {
    setState(() {
      _loading = true;
      _error = null;
      _statusMessage = 'Waiting for authorization...';
    });
    try {
      final res = await http
          .get(
            Uri.parse(
              '${SimklStrings.apiBase}/oauth/pin?client_id=${SimklStrings.clientId}'
              '&redirect_uri=${Uri.encodeComponent(SimklStrings.redirectUri)}',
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

      _pollIntervalSec = intervalSec.clamp(4, 15);
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        Duration(seconds: _pollIntervalSec),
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

  Future<void> _pollStatus({bool manual = false}) async {
    final code = _userCode;
    if (code == null || _cancelled || _polling) return;
    _polling = true;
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

      if (!mounted || _cancelled) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final result = data['result']?.toString().toUpperCase();
        if (result == 'OK') {
          final token = data['access_token']?.toString() ?? '';
          if (token.isNotEmpty) {
            _pollTimer?.cancel();
            _cancelled = true;
            setState(() => _statusMessage = 'Verified! Loading your Simkl profile...');
            try {
              await Simkl.saveToken(token);
              if (mounted) {
                Navigator.pop(context);
                snackString('Logged in to Simkl!');
              }
            } catch (e) {
              if (mounted) {
                setState(() {
                  _error = 'Simkl verification failed: $e';
                });
              }
            }
            return;
          }
        } else if (manual && mounted) {
          final msg = data['message']?.toString() ?? 'Authorization pending';
          setState(() => _statusMessage = '$msg — enter PIN $code on simkl.com/pin');
        }
      } else if (res.statusCode == 400 || res.statusCode == 404) {
        _pollTimer?.cancel();
        if (mounted) {
          setState(() => _error = 'PIN expired or invalid (${res.statusCode}). Tap Retry.');
        }
      } else if (manual && mounted) {
        setState(() => _statusMessage = 'Simkl returned HTTP ${res.statusCode}, retrying...');
      }
    } catch (e) {
      if (mounted && manual) {
        setState(() => _statusMessage = 'Network check failed, retrying...');
      }
    } finally {
      _polling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final targetUrl =
        (_verificationUrl != null && _verificationUrl!.isNotEmpty)
            ? _verificationUrl!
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
              '1. Tap "Open simkl.com/pin" below and enter this PIN:',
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
              onPressed: () {
                if (_userCode != null) {
                  Clipboard.setData(ClipboardData(text: _userCode!));
                  snackString('PIN $_userCode copied! Paste it at simkl.com/pin');
                }
                launchUrl(
                  Uri.parse(targetUrl),
                  mode: LaunchMode.externalApplication,
                );
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Open simkl.com/pin'),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _statusMessage,
                    style: const TextStyle(fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        if (!_loading && _error == null)
          TextButton(
            onPressed: () => _pollStatus(manual: true),
            child: const Text('Check Now'),
          ),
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
