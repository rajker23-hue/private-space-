import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'vault_channel.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorWidget.builder = (details) => Material(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SelectableText('UI error:\n${details.exceptionAsString()}'),
        ),
      );
  runApp(const PrivateSpaceApp());
}

ThemeData _theme(Brightness b) => ThemeData(
      useMaterial3: true,
      brightness: b,
      colorSchemeSeed: const Color(0xFF2F6BFF),
    );

class PrivateSpaceApp extends StatelessWidget {
  const PrivateSpaceApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Private Space',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.system,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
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
  String? err;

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
    try {
      final v = await VaultChannel.status();
      if (mounted) {
        setState(() {
          s = v;
          err = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => err = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (err != null) {
      return Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SelectableText('Startup error:\n$err'),
          ),
        ),
      );
    }
    final st = s;
    if (st == null) return const Scaffold(body: SizedBox.expand());
    if (!st.isSetup) {
      return AuthScreen(key: const ValueKey('setup'), setup: true, status: st, onDone: refresh);
    }
    if (!st.unlocked) {
      return AuthScreen(key: const ValueKey('unlock'), setup: false, status: st, onDone: refresh);
    }
    return Dashboard(status: st, onChanged: refresh);
  }
}

// ---------------------------------------------------------------- Auth

class AuthScreen extends StatefulWidget {
  final bool setup;
  final VaultStatus status;
  final VoidCallback onDone;
  const AuthScreen({super.key, required this.setup, required this.status, required this.onDone});
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  static const pinLen = 6;
  String entry = '';
  String? first;
  String? error;
  bool busy = false;
  bool pwMode = false;
  final pwCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (!widget.setup && widget.status.biometricEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => bio());
    }
  }

  @override
  void dispose() {
    pwCtl.dispose();
    super.dispose();
  }

  String get title {
    if (!widget.setup) return 'Private Space';
    return first == null ? 'Create a PIN' : 'Confirm your PIN';
  }

  String get subtitle {
    if (!widget.setup) return pwMode ? 'Enter your password' : 'Enter your PIN to unlock';
    if (first == null) return pwMode ? 'Choose a password (6+ characters)' : 'Choose a 6-digit PIN';
    return 'Enter it once more';
  }

  void tap(String d) {
    if (busy || entry.length >= pinLen) return;
    setState(() {
      entry += d;
      error = null;
    });
    if (entry.length == pinLen) submit(entry);
  }

  void back() {
    if (busy || entry.isEmpty) return;
    setState(() => entry = entry.substring(0, entry.length - 1));
  }

  String _message(PlatformException e) {
    if (e.code == 'BAD_PIN') {
      final left = e.details is int ? e.details as int : 0;
      return left > 0 ? 'Wrong code. $left tries left before a delay.' : 'Wrong code.';
    }
    if (e.code == 'LOCKED_OUT') {
      final until = e.details is int ? e.details as int : 0;
      final secs = (until - DateTime.now().millisecondsSinceEpoch) ~/ 1000;
      return 'Too many tries. Wait ${secs > 0 ? secs : 1}s.';
    }
    return e.message ?? 'Something went wrong';
  }

  Future<void> submit(String value) async {
    if (value.length < 6) {
      setState(() => error = 'Use at least 6 characters');
      return;
    }
    if (widget.setup) {
      if (first == null) {
        setState(() {
          first = value;
          entry = '';
          pwCtl.clear();
        });
        return;
      }
      if (value != first) {
        setState(() {
          error = 'Codes did not match. Start again.';
          first = null;
          entry = '';
          pwCtl.clear();
        });
        return;
      }
    }
    setState(() => busy = true);
    try {
      if (widget.setup) {
        await VaultChannel.setup(value);
      } else {
        await VaultChannel.unlockPin(value);
      }
      widget.onDone();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        entry = '';
        pwCtl.clear();
        error = _message(e);
      });
    }
  }

  Future<void> bio() async {
    try {
      await VaultChannel.unlockBiometric();
      widget.onDone();
    } on PlatformException catch (e) {
      if (e.code == 'BIO_INVALIDATED') {
        if (mounted) setState(() => error = e.message);
        widget.onDone();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(color: cs.primaryContainer, shape: BoxShape.circle),
                  child: Icon(Icons.lock_rounded, size: 30, color: cs.onPrimaryContainer),
                ),
                const SizedBox(height: 20),
                Text(title, style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 6),
                Text(subtitle, style: TextStyle(color: cs.onSurfaceVariant)),
                const SizedBox(height: 28),
                if (pwMode) ...[
                  TextField(
                    controller: pwCtl,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Password'),
                    onSubmitted: (v) => submit(v),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: busy ? null : () => submit(pwCtl.text),
                    child: Text(widget.setup ? 'Continue' : 'Unlock'),
                  ),
                ] else ...[
                  _Dots(filled: entry.length, total: pinLen),
                  const SizedBox(height: 28),
                  _Keypad(
                    onDigit: tap,
                    onBack: back,
                    onBio: (!widget.setup && widget.status.biometricEnabled) ? bio : null,
                  ),
                ],
                SizedBox(
                  height: 44,
                  child: Center(
                    child: busy
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : (error != null ? Text(error!, textAlign: TextAlign.center, style: TextStyle(color: cs.error)) : null),
                  ),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                            pwMode = !pwMode;
                            entry = '';
                            pwCtl.clear();
                            error = null;
                          }),
                  child: Text(pwMode ? 'Use PIN instead' : 'Use a password instead'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  final int filled, total;
  const _Dots({required this.filled, required this.total});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < total; i++)
          Container(
            width: 14,
            height: 14,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < filled ? cs.primary : Colors.transparent,
              border: Border.all(color: i < filled ? cs.primary : cs.outline, width: 1.5),
            ),
          ),
      ],
    );
  }
}

class _Keypad extends StatelessWidget {
  final void Function(String) onDigit;
  final VoidCallback onBack;
  final VoidCallback? onBio;
  const _Keypad({required this.onDigit, required this.onBack, this.onBio});

  Widget _key(BuildContext context, {String? label, IconData? icon, VoidCallback? onTap}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(6),
      child: SizedBox(
        width: 72,
        height: 72,
        child: onTap == null
            ? null
            : InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: Center(
                  child: label != null
                      ? Text(label, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w400))
                      : Icon(icon, size: 26, color: cs.onSurfaceVariant),
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget row(List<String> ds) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [for (final d in ds) _key(context, label: d, onTap: () => onDigit(d))],
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row(['1', '2', '3']),
        row(['4', '5', '6']),
        row(['7', '8', '9']),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _key(context, icon: Icons.fingerprint, onTap: onBio),
            _key(context, label: '0', onTap: () => onDigit('0')),
            _key(context, icon: Icons.backspace_outlined, onTap: onBack),
          ],
        ),
      ],
    );
  }
}

// ----------------------------------------------------------- Dashboard

class Dashboard extends StatelessWidget {
  final VaultStatus status;
  final VoidCallback onChanged;
  const Dashboard({super.key, required this.status, required this.onChanged});

  static const _autoLockOptions = <int, String>{
    0: 'Immediately',
    15000: '15 seconds',
    30000: '30 seconds',
    60000: '1 minute',
    300000: '5 minutes',
  };

  String get _autoLockLabel => _autoLockOptions[status.autoLockMs] ?? '${status.autoLockMs ~/ 1000} seconds';

  Future<void> _pickAutoLock(BuildContext context) async {
    final pick = await showModalBottomSheet<int>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Auto-lock after leaving the app', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            for (final e in _autoLockOptions.entries)
              ListTile(
                title: Text(e.value),
                trailing: e.key == status.autoLockMs ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(c, e.key),
              ),
          ],
        ),
      ),
    );
    if (pick != null) {
      await VaultChannel.setAutoLockMs(pick);
      onChanged();
    }
  }

  Future<void> _changePin(BuildContext context) async {
    final oldC = TextEditingController();
    final newC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Change PIN / password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: oldC, obscureText: true, decoration: const InputDecoration(labelText: 'Current')),
            TextField(controller: newC, obscureText: true, decoration: const InputDecoration(labelText: 'New (6+ characters)')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Change')),
        ],
      ),
    );
    final oldPin = oldC.text;
    final newPin = newC.text;
    oldC.dispose();
    newC.dispose();
    if (ok != true) return;
    try {
      await VaultChannel.changePin(oldPin, newPin);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN changed')));
      }
    } on PlatformException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.code == 'BAD_PIN' ? 'Current PIN was wrong' : (e.message ?? 'Failed'))));
      }
    }
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          children: [
            Row(
              children: [
                Expanded(child: Text('Private Space', style: tt.headlineMedium)),
                IconButton.filledTonal(
                  tooltip: 'Lock now',
                  icon: const Icon(Icons.lock_outline),
                  onPressed: () async {
                    await VaultChannel.lock();
                    onChanged();
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Wrap(
              spacing: 8,
              children: [
                Chip(avatar: Icon(Icons.verified_user_outlined, size: 18), label: Text('Encrypted')),
                Chip(avatar: Icon(Icons.lock_clock_outlined, size: 18), label: Text('Unlocked')),
              ],
            ),
            const SizedBox(height: 24),
            Text('Apps', style: tt.titleMedium),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Icon(Icons.apps_rounded, size: 40, color: cs.onSurfaceVariant),
                    const SizedBox(height: 10),
                    Text('No private apps yet', style: tt.titleSmall),
                    const SizedBox(height: 4),
                    Text(
                      'Adding and installing apps is the next feature and is not built yet.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        OutlinedButton(onPressed: null, child: Text('Add apps')),
                        SizedBox(width: 12),
                        OutlinedButton(onPressed: null, child: Text('Install APK')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text('Security', style: tt.titleMedium),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.fingerprint),
                    title: const Text('Fingerprint unlock'),
                    subtitle: Text(status.biometricAvailable ? 'Hardware-backed key' : 'Add a fingerprint in phone settings first'),
                    value: status.biometricEnabled,
                    onChanged: !status.biometricAvailable
                        ? null
                        : (on) async {
                            try {
                              if (on) {
                                await VaultChannel.enableBiometric();
                              } else {
                                await VaultChannel.disableBiometric();
                              }
                            } on PlatformException catch (_) {}
                            onChanged();
                          },
                  ),
                  ListTile(
                    leading: const Icon(Icons.timer_outlined),
                    title: const Text('Auto-lock'),
                    subtitle: Text(_autoLockLabel),
                    onTap: () => _pickAutoLock(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.password_rounded),
                    title: const Text('Change PIN / password'),
                    onTap: () => _changePin(context),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Text('Network', style: tt.titleMedium),
            const SizedBox(height: 8),
            const Card(
              child: ListTile(
                enabled: false,
                leading: Icon(Icons.vpn_key_outlined),
                title: Text('VPN settings'),
                subtitle: Text('Not built yet'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
