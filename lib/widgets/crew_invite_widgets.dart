import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/supabase_service.dart';
import '../utils/crew_code.dart';

/// Line shown under a new join code.
const String crewInviteHowTo =
    'Ask them to sign up in CoverTrack, then tap Join a crew and enter this '
    'code. It works for $crewCodeValidDays days.';

/// Makes a join code for the signed-in company admin and shows it large
/// with a Copy button.
Future<void> showCrewInviteSheet(BuildContext context) async {
  final supabase = context.read<SupabaseService>();
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => _CrewInviteSheet(supabase: supabase),
  );
}

class _CrewInviteSheet extends StatefulWidget {
  const _CrewInviteSheet({required this.supabase});

  final SupabaseService supabase;

  @override
  State<_CrewInviteSheet> createState() => _CrewInviteSheetState();
}

class _CrewInviteSheetState extends State<_CrewInviteSheet> {
  String? _code;
  String? _error;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _makeCode();
  }

  Future<void> _makeCode() async {
    setState(() {
      _code = null;
      _error = null;
      _copied = false;
    });
    try {
      final code = await widget.supabase.createCrewInvite();
      if (!mounted) return;
      setState(() => _code = code);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _copy() async {
    final code = _code;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = _code;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Invite a crew member', style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              const SizedBox(height: 12),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: _makeCode,
                child: const Text('Try again'),
              ),
            ] else if (code == null)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircularProgressIndicator(),
                ),
              )
            else ...[
              Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SelectableText(
                    code,
                    key: const ValueKey('crew_invite_code'),
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 4,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: _copy,
                icon: Icon(_copied ? Icons.check : Icons.copy),
                label: Text(_copied ? 'Copied' : 'Copy'),
              ),
              const SizedBox(height: 12),
              const Text(crewInviteHowTo),
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks for a join code and joins that crew. Returns the admin's name on
/// success, or null when cancelled.
Future<String?> showJoinCrewDialog(BuildContext context) {
  final supabase = context.read<SupabaseService>();
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => _JoinCrewDialog(supabase: supabase),
  );
}

class _JoinCrewDialog extends StatefulWidget {
  const _JoinCrewDialog({required this.supabase});

  final SupabaseService supabase;

  @override
  State<_JoinCrewDialog> createState() => _JoinCrewDialogState();
}

class _JoinCrewDialogState extends State<_JoinCrewDialog> {
  final _controller = TextEditingController();
  String? _error;
  bool _joining = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    if (_joining) return;
    final code = normalizeCrewCode(_controller.text);
    if (!looksLikeCrewCode(code)) {
      setState(() => _error = 'Enter the 8 character code from your company.');
      return;
    }
    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      final name = await widget.supabase.joinCrew(code);
      if (!mounted) return;
      Navigator.pop(context, name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _joining = false;
        _error = crewJoinErrorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Join a crew'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Enter the code your company admin gave you.'),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              enabled: !_joining,
              autofocus: true,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _join(),
              decoration: InputDecoration(
                labelText: 'Code',
                errorText: _error,
                errorMaxLines: 3,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _joining ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _joining ? null : _join,
          child: _joining
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Join'),
        ),
      ],
    );
  }
}
