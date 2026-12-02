import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'vault_channel.dart';

void main() => runApp(const PrivateSpaceApp());

class PrivateSpaceApp extends StatelessWidget {
  const PrivateSpaceApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Private Space',
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF1428A0)),
        home: const Gate(),
      );
}

/// Re-checks native vault state whenever the app returns to the foreground,
/// so auto-lock is always honoured by the UI.
class Gate extends StatefulWidget {
  const Gate({super.key});
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> with WidgetsBindingObserver {
  VaultStatus? s;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState st) {
    if (st == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    final v = await VaultChannel.status();
    if (mounted) setState(() => s = v);
  }

  @override
  Widget build(BuildContext context) {
    final st = s;
    if (st == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (!st.isSetup) return AuthScreen(setup: true, status: st, onDone: refresh);
    if (!st.unlocked) return AuthScreen(setup: false, status: st, onDone: refresh);
    return Dashboard(status: st, onChanged: refresh);
  }
}

class AuthScreen extends StatefulWidget {
  final bool setup;
  final VaultStatus status;
  final VoidCallback onDone;
  const AuthScreen({super.key, required this.setup, required this.status, required this.onDone});
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final pin = TextEditingController(), confirm = TextEditingController();
  String? error;

  Future<void> submit() async {
    try {
      if (widget.setup) {
        if (pin.text.length < 6) return setState(() => error = 'Use at least 6 characters');
        if (pin.text != confirm.text) return setState(() => error = 'PINs do not match');
        await VaultChannel.setup(pin.text);
      } else {
        await VaultChannel.unlockPin(pin.text);
      }
      pin.clear();
      confirm.clear();
      widget.onDone();
    } on PlatformException catch (e) {
      setState(() {
        if (e.code == 'BAD_PIN') {
          error = 'Wrong PIN. ${e.details} attempts before a delay.';
        } else if (e.code == 'LOCKED_OUT') {
          final secs = ((e.details as int) - DateTime.now().millisecondsSinceEpoch) ~/ 1000;
          error = 'Too many attempts. Try again in ${secs > 0 ? secs : 1}s.';
        } else {
          error = e.message;
        }
      });
    }
  }

  Future<void> bio() async {
    try {
      await VaultChannel.unlockBiometric();
      widget.onDone();
    } on PlatformException catch (e) {
      if (e.code == 'BIO_INVALIDATED') {
        setState(() => error = e.message);
        widget.onDone();
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Icon(Icons.lock_outline, size: 56),
              const SizedBox(height: 12),
              Text(widget.setup ? 'Create your PIN' : 'Private Space',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 24),
              TextField(
                controller: pin,
                obscureText: true,
                autofillHints: const [],
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'PIN / password (6+)', border: OutlineInputBorder()),
                onSubmitted: (_) => widget.setup ? null : submit(),
              ),
              if (widget.setup) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: confirm,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Confirm', border: OutlineInputBorder()),
                ),
              ],
              if (error != null)
                Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: Colors.red))),
              const SizedBox(height: 20),
              FilledButton(onPressed: submit, child: Text(widget.setup ? 'Create' : 'Unlock')),
              if (!widget.setup && widget.status.biometricEnabled)
                TextButton.icon(onPressed: bio, icon: const Icon(Icons.fingerprint), label: const Text('Use fingerprint')),
            ]),
          ),
        ),
      );
}

/// Phase 2 dashboard: only controls that are really wired to native code.
/// App cloning, installs and VPN arrive in Phases 3 and 4; no placeholders are faked here.
class Dashboard extends StatelessWidget {
  final VaultStatus status;
  final VoidCallback onChanged;
  const Dashboard({super.key, required this.status, required this.onChanged});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Private Space'), actions: [
          IconButton(
            icon: const Icon(Icons.lock),
            tooltip: 'Lock now',
            onPressed: () async {
              await VaultChannel.lock();
              onChanged();
            },
          ),
        ]),
        body: ListView(children: [
          const ListTile(
            leading: Icon(Icons.verified_user),
            title: Text('Vault unlocked'),
            subtitle: Text('Encrypted storage is active (AES-256-GCM).'),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.fingerprint),
            title: const Text('Fingerprint unlock'),
            subtitle: Text(status.biometricAvailable ? 'Keystore-bound key' : 'No strong biometric enrolled'),
            value: status.biometricEnabled,
            onChanged: !status.biometricAvailable
                ? null
                : (on) async {
                    try {
                      on ? await VaultChannel.enableBiometric() : await VaultChannel.disableBiometric();
                    } on PlatformException catch (_) {}
                    onChanged();
                  },
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Auto-lock after leaving app'),
            subtitle: Text(status.autoLockMs == 0 ? 'Immediately' : '${status.autoLockMs ~/ 1000}s'),
            onTap: () async {
              final pick = await showMenu<int>(
                context: context,
                position: const RelativeRect.fromLTRB(100, 200, 0, 0),
                items: const [
                  PopupMenuItem(value: 0, child: Text('Immediately')),
                  PopupMenuItem(value: 15000, child: Text('15 seconds')),
                  PopupMenuItem(value: 30000, child: Text('30 seconds')),
                  PopupMenuItem(value: 60000, child: Text('1 minute')),
                  PopupMenuItem(value: 300000, child: Text('5 minutes')),
                ],
              );
              if (pick != null) {
                await VaultChannel.setAutoLockMs(pick);
                onChanged();
              }
            },
          ),
        ]),
      );
}
