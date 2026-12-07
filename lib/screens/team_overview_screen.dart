import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/property_model.dart';
import '../models/user_model.dart';
import '../services/supabase_service.dart';
import 'plan_selection_screen.dart';
import 'property_detail_screen.dart';
import '../widgets/app_ui.dart';
import '../widgets/crew_invite_widgets.dart';

class TeamOverviewScreen extends StatefulWidget {
  const TeamOverviewScreen({Key? key}) : super(key: key);

  @override
  State<TeamOverviewScreen> createState() => _TeamOverviewScreenState();
}

class _TeamOverviewScreenState extends State<TeamOverviewScreen> {
  List<Property> _properties = [];
  List<UserProfile> _allWorkers = [];
  Map<String, UserProfile> _workerMap =
      {}; // id -> UserProfile for quick lookup
  bool _isLoading = true;
  bool _isSaving = false;
  // False for anyone who isn't a company admin; they see an upgrade screen.
  bool _isCompanyAdmin = true;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  void _openPropertyDetail(Property property) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PropertyDetailScreen(property: property),
      ),
    ).then((_) => _loadData());
  }

  String _workerDisplayName(UserProfile worker) {
    final local = worker.email.split('@').first.trim();
    if (local.isEmpty) return worker.email;
    final normalized = local.replaceAll(RegExp(r'[._-]+'), ' ');
    return normalized
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) =>
            '${part[0].toUpperCase()}${part.length > 1 ? part.substring(1) : ''}')
        .join(' ');
  }

  List<UserProfile> _assignedWorkersFor(Property property) {
    if (property.assignedTo.isEmpty) return const [];
    return property.assignedTo
        .map((wid) => _workerMap[wid])
        .whereType<UserProfile>()
        .toList();
  }

  Future<void> _loadData() async {
    final supabase = context.read<SupabaseService>();
    final adminId = supabase.currentUserId;
    if (adminId == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isCompanyAdmin = false;
        });
      }
      return;
    }

    try {
      final profile = await supabase.fetchCurrentUserProfile();
      // A null profile here means it couldn't be loaded, not "not an admin".
      if (profile == null) throw Exception('Profile could not be loaded');
      final role = profile.role.toLowerCase();
      final tier = UserProfile.normalizeTierValue(profile.tier);
      final isCorporateAdmin = role == 'corporate_admin' ||
          (tier == 'corporate' && role != 'worker');

      if (!isCorporateAdmin) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isCompanyAdmin = false;
          });
        }
        return;
      }

      // Fetch all properties owned by this admin
      final properties = await supabase.fetchUserProperties(
        adminId,
        userRole: 'corporate_admin',
      );

      // The team comes from the server: workers already on this admin's
      // properties, plus workers who can be assigned.
      final teamWorkers = await supabase.fetchTeamWorkers(adminId);
      final assignable = await supabase.fetchAssignableWorkers();

      final workerMap = <String, UserProfile>{};
      for (final worker in [...teamWorkers, ...assignable]) {
        if (worker.id == adminId) continue;
        workerMap[worker.id] = worker;
      }
      final workersList = workerMap.values.toList()
        ..sort((a, b) => a.email.toLowerCase().compareTo(b.email.toLowerCase()));

      if (mounted) {
        setState(() {
          _properties = properties;
          _allWorkers = workersList;
          _workerMap = workerMap;
          _isCompanyAdmin = true;
          _loadFailed = false;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Team overview load failed: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadFailed = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          AppSnackBar.error("Couldn't load your team. Check your connection and try again."),
        );
      }
    }
  }

  void _openPlans() {
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => PlanSelectionScreen(onPlanSelected: () {}),
          ),
        )
        .then((_) {
      if (!mounted) return;
      setState(() => _isLoading = true);
      _loadData();
    });
  }

  Widget _buildMessageState({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (action != null) ...[
              const SizedBox(height: 20),
              action,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_isCompanyAdmin) {
      return _buildMessageState(
        icon: Icons.groups_outlined,
        title: 'Team features are for company accounts',
        message:
            'With a Corporate plan you can add your crew, assign properties and see team analytics.',
        action: FilledButton.icon(
          onPressed: _openPlans,
          icon: const Icon(Icons.upgrade),
          label: const Text('See Corporate plan'),
        ),
      );
    }
    if (_loadFailed && _properties.isEmpty) {
      return _buildMessageState(
        icon: Icons.cloud_off_outlined,
        title: "Couldn't load your team",
        message: 'Check your connection and try again.',
        action: OutlinedButton.icon(
          onPressed: () {
            setState(() => _isLoading = true);
            _loadData();
          },
          icon: const Icon(Icons.refresh),
          label: const Text('Try again'),
        ),
      );
    }
    if (_properties.isEmpty) {
      return _buildMessageState(
        icon: Icons.home_work_outlined,
        title: 'No properties yet',
        message:
            'Add a property from the dashboard, then come back here to assign your team to it.',
      );
    }
    return _buildPropertyList();
  }

  Future<void> _updateAssignments(
    String propertyId,
    List<String> newAssignments,
  ) async {
    try {
      setState(() => _isSaving = true);
      final supabase = context.read<SupabaseService>();

      await supabase.updatePropertyAssignments(
        propertyId: propertyId,
        assignedTo: newAssignments,
      );

      // Update local state
      final idx = _properties.indexWhere((p) => p.id == propertyId);
      if (idx >= 0 && mounted) {
        // copyWith keeps every other field, including the outer boundary,
        // boundary mode and recommended path.
        final updatedProperty =
            _properties[idx].copyWith(assignedTo: newAssignments);

        setState(() {
          _properties[idx] = updatedProperty;
        });
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Team assignments saved.'),
            duration: Duration(seconds: 1),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final text = e.toString();
        ScaffoldMessenger.of(context).showSnackBar(
          AppSnackBar.error(text.contains('Only your own crew members')
              ? text.replaceFirst('Exception: ', '')
              : "Couldn't save the assignments. Check your connection and try again."),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _showAssignmentDialog(Property property) {
    List<String> selectedWorkers = List.from(property.assignedTo);

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Assign workers'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Property: ${property.name}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 16),
                if (_allWorkers.isEmpty)
                  // The team is everyone already on one of your properties,
                  // so a new worker is added by email from a property page.
                  const Text(
                      'No crew members yet. Tap Invite a crew member at the top to send someone a code.',
                      style: TextStyle(color: Colors.grey))
                else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _allWorkers
                        .where((worker) =>
                            selectedWorkers.contains(worker.id) ||
                            SupabaseService.isOwnCrew(
                                worker, SupabaseService().currentUserId))
                        .map((worker) {
                      final isSelected = selectedWorkers.contains(worker.id);
                      return FilterChip(
                        label: Text(worker.email),
                        selected: isSelected,
                        onSelected: (selected) {
                          setState(() {
                            if (selected) {
                              selectedWorkers.add(worker.id);
                            } else {
                              selectedWorkers.remove(worker.id);
                            }
                          });
                        },
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: _isSaving
                  ? null
                  : () {
                      _updateAssignments(property.id, selectedWorkers);
                      Navigator.pop(context);
                    },
              child: _isSaving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Team overview'),
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Invite a crew member',
            icon: const Icon(Icons.person_add_alt_1_outlined),
            onPressed: () => showCrewInviteSheet(context),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildPropertyList() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Summary stats
          _buildSummaryCards(),
          const SizedBox(height: 24),
          // Properties with assignments
          Text(
            'All properties',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _properties.length,
            itemBuilder: (context, index) {
              final property = _properties[index];
              final assignedWorkers = _assignedWorkersFor(property);

              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openPropertyDetail(property),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment:
                              MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    property.name,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                  if (property.address != null)
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(
                                              top: 4),
                                      child: Text(
                                        property.address!,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            const Icon(
                              Icons.group,
                              size: 18,
                              color: Colors.blue,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Assigned workers (${assignedWorkers.length})',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (assignedWorkers.isEmpty)
                          const Text(
                            'No workers assigned',
                            style: TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          )
                        else
                          ...assignedWorkers.map(
                            (worker) => Padding(
                              padding:
                                  const EdgeInsets.only(bottom: 6),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 12,
                                    child: Text(
                                      worker.email.isNotEmpty
                                          ? worker.email[0]
                                              .toUpperCase()
                                          : 'W',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${_workerDisplayName(worker)}  (${worker.email})',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _isSaving
                                ? null
                                : () =>
                                    _showAssignmentDialog(property),
                            icon: const Icon(Icons.edit),
                            label: const Text('Manage workers'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCards() {
    final int totalWorkers = _allWorkers.length;
    // Same rule as each property card, so the counts agree with the list.
    final int propertiesWithWorkers =
        _properties.where((p) => _assignedWorkersFor(p).isNotEmpty).length;
    final int activeWorkers = _allWorkers
        .where(
          (w) => _properties.any((p) => p.assignedTo.contains(w.id)),
        )
        .length;

    final stats = <({String label, int value, Color? color})>[
      (label: 'Total properties', value: _properties.length, color: null),
      (label: 'Team members', value: totalWorkers, color: null),
      (
        label: 'Assigned properties',
        value: propertiesWithWorkers,
        color: Colors.green,
      ),
      (label: 'Active workers', value: activeWorkers, color: Colors.deepPurple),
    ];

    // Two cards per row so the numbers fit on small phones.
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 12.0;
        final cardWidth = (constraints.maxWidth - spacing) / 2;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final stat in stats)
              SizedBox(
                width: cardWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          stat.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.grey, fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${stat.value}',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                            color: stat.color,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
