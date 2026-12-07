import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/bug_report_service.dart';

class BugReportScreen extends StatefulWidget {
  const BugReportScreen({Key? key, this.title = 'Report a Bug'})
      : super(key: key);

  final String title;

  @override
  State<BugReportScreen> createState() => _BugReportScreenState();
}

class _BugReportScreenState extends State<BugReportScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descController = TextEditingController();
  final _emailController = TextEditingController();

  BugCategory _category = BugCategory.other;
  bool _isSubmitting = false;
  bool _isSignedIn = false;
  String _startEmail = '';
  bool _hasTypedText = false;

  @override
  void initState() {
    super.initState();
    final user = Supabase.instance.client.auth.currentUser;
    _isSignedIn = user != null;
    final email = user?.email;
    if (email != null) {
      _emailController.text = email;
      _startEmail = email;
    }
    _titleController.addListener(_updateTypedText);
    _descController.addListener(_updateTypedText);
    _emailController.addListener(_updateTypedText);
  }

  /// True once the user has typed something that Back would throw away.
  void _updateTypedText() {
    final typed = _titleController.text.trim().isNotEmpty ||
        _descController.text.trim().isNotEmpty ||
        _emailController.text.trim() != _startEmail.trim();
    if (typed != _hasTypedText) {
      setState(() => _hasTypedText = typed);
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard your message?'),
        content: const Text('What you typed will be lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      await BugReportService().submit(
        title: _titleController.text,
        description: _descController.text,
        category: _category,
        userEmail: _emailController.text.trim().isEmpty
            ? null
            : _emailController.text.trim(),
        platformInfo: _buildPlatformInfo(),
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Report submitted. Thank you.'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      debugPrint('Bug report failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't send. Check your connection and try again."),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  String _buildPlatformInfo() {
    final parts = <String>[];
    if (kIsWeb) {
      parts.add('Platform: Web');
    } else {
      try {
        parts.add('OS: ${defaultTargetPlatform.name}');
      } catch (_) {
        parts.add('Platform: unknown');
      }
    }
    parts.add('Build mode: ${kReleaseMode ? 'release' : kProfileMode ? 'profile' : 'debug'}');
    return parts.join(' | ');
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return PopScope<Object?>(
      canPop: !_hasTypedText,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Found something broken or have a question? Tell us what happened and we will look into it.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurface.withValues(alpha: 0.7),
                      ),
                ),
                const SizedBox(height: 24),
                DropdownButtonFormField<BugCategory>(
                  initialValue: _category,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: BugCategory.values
                      .map(
                        (c) => DropdownMenuItem<BugCategory>(
                          value: c,
                          child: Text(c.label, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _category = v ?? BugCategory.other;
                    });
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _titleController,
                  decoration: const InputDecoration(
                    labelText: 'Short summary *',
                    border: OutlineInputBorder(),
                  ),
                  maxLength: 120,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'Please enter a summary';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _descController,
                  decoration: const InputDecoration(
                    labelText: 'Steps to reproduce and details *',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                  maxLines: 6,
                  maxLength: 2000,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'Please describe the issue';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _emailController,
                  decoration: InputDecoration(
                    labelText: _isSignedIn
                        ? 'Contact email (optional)'
                        : 'Your email (so we can reply)',
                    border: const OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  validator: (v) => BugReportService.isValidOptionalEmail(v)
                      ? null
                      : 'Enter a valid email, or leave this blank',
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _isSubmitting ? null : _submit,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_outlined),
                    label: Text(_isSubmitting ? 'Submitting...' : 'Submit Report'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

