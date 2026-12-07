import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../constants/app_constants.dart';
import '../models/plan_model.dart';
import '../models/user_model.dart';
import '../services/stripe_service.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import 'bug_report_screen.dart';
import 'login_screen.dart';

class PlanSelectionScreen extends StatefulWidget {
  final VoidCallback onPlanSelected;

  const PlanSelectionScreen({
    Key? key,
    required this.onPlanSelected,
  }) : super(key: key);

  @override
  State<PlanSelectionScreen> createState() => _PlanSelectionScreenState();
}

class _PlanSelectionScreenState extends State<PlanSelectionScreen> {
  BillingPeriod _selectedPeriod = BillingPeriod.lifetime;
  bool _isProcessing = false;
  PlanType? _selectedPlan;
  PlanType? _currentPlan;
  String? _currentPlanName;
  String? _currentRole;

  @override
  void initState() {
    super.initState();
    _loadCurrentPlan();
  }

  /// Reads the signed in user's tier so their current plan can be marked.
  Future<void> _loadCurrentPlan() async {
    final supabase = context.read<SupabaseService>();
    if (supabase.currentUser == null) return;
    final profile = await supabase.fetchCurrentUserProfile();
    if (!mounted || profile == null) return;
    final tier = UserProfile.normalizeTierValue(profile.tier);
    PlanType? current;
    for (final type in PlanType.values) {
      if (_tierFromPlanType(type) == tier) current = type;
    }
    setState(() {
      _currentPlan = current;
      _currentPlanName = current != null
          ? Plan.getPlanByType(current)?.name
          : profile.getTierDisplayName();
      _currentRole = profile.role;
    });
  }

  Future<bool> _confirmSwitch(Plan plan) async {
    final makesWorkerAdmin =
        plan.type == PlanType.corporate && _currentRole == 'worker';
    final current = _currentPlanName;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Switch to ${plan.name}?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                current != null
                    ? "You're on $current now. You can switch back anytime while CoverTrack is free."
                    : 'You can switch back anytime while CoverTrack is free.',
              ),
              if (makesWorkerAdmin) ...[
                const SizedBox(height: 12),
                const Text(
                  "This makes you a company admin. You'll stop seeing jobs your company assigned to you.",
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Switch'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  String _tierFromPlanType(PlanType planType) {
    switch (planType) {
      case PlanType.hobbyist:
        return 'hobbyist';
      case PlanType.soloProfessional:
        return 'solo_professional';
      case PlanType.premiumSolo:
        return 'premium_solo';
      case PlanType.largeIndividual:
        return 'individual_large_land';
      case PlanType.corporate:
        return 'corporate';
    }
  }

  /// Only the Corporate plan changes the role (to company admin). Other
  /// plans leave the current role alone, so a worker or admin isn't reset.
  String? _roleFromPlanType(PlanType planType) {
    if (planType == PlanType.corporate) return 'corporate_admin';
    return null;
  }

  bool get _isFreeBeta => AppConstants.enableFreeBetaPlanActivation;

  /// The billing period to check out with. Plans without a price for the
  /// selected period (for example Corporate has no lifetime option) use the
  /// period they do offer.
  BillingPeriod _periodFor(Plan plan) {
    if (plan.getPrice(_selectedPeriod) > 0) return _selectedPeriod;
    for (final period in BillingPeriod.values) {
      if (plan.getPrice(period) > 0) return period;
    }
    return _selectedPeriod;
  }

  void _showMessage(String message, {Color? color}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: color),
    );
  }

  Future<void> _selectPlan(PlanType planType) async {
    if (_isProcessing || planType == _currentPlan) return;
    final supabase = context.read<SupabaseService>();

    // Not signed in: send them to sign up first instead of failing.
    if (supabase.currentUser == null) {
      _showMessage('Create a free account to choose a plan.');
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const LoginScreen(startInSignUpMode: true),
        ),
      );
      if (mounted) _loadCurrentPlan();
      return;
    }

    final chosen = Plan.getPlanByType(planType);
    if (_isFreeBeta && chosen != null) {
      if (!await _confirmSwitch(chosen)) return;
      if (!mounted || _isProcessing) return;
    }

    setState(() {
      _isProcessing = true;
      _selectedPlan = planType;
    });

    try {
      final planName = Plan.getPlanByType(planType)?.name ?? 'Your plan';

      if (_isFreeBeta) {
        // Free beta: turn the plan on right away, no charge. This is the
        // only place the app writes the tier itself.
        await supabase.updateCurrentUserTier(
          _tierFromPlanType(planType),
          role: _roleFromPlanType(planType),
        );

        if (!mounted) return;
        setState(() {
          _currentPlan = planType;
          _currentPlanName = planName;
        });
        _showMessage(
          '$planName is on. Free during beta.',
          color: Colors.green,
        );
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) {
            widget.onPlanSelected();
            Navigator.pop(context);
          }
        });
        return;
      }

      // Paid mode: open checkout. The plan changes on our server once the
      // payment goes through, never from the app.
      final plan = Plan.getPlanByType(planType);
      final success = plan != null &&
          await StripePaymentService().initiateCheckout(
            planType: planType,
            billingPeriod: _periodFor(plan),
            userEmail: supabase.currentUser?.email ?? '',
            userId: supabase.currentUserId ?? '',
          );

      if (!success) {
        _showMessage(
          "Checkout isn't available right now. Please try again later, or tap Contact support.",
          color: Colors.red,
        );
        return;
      }

      _showMessage(
        'Finish checkout in your browser. $planName turns on once payment goes through.',
      );
    } catch (e) {
      debugPrint('Plan selection failed: $e');
      _showMessage(
        "Couldn't change your plan. Check your connection and try again.",
        color: Colors.red,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _selectedPlan = null;
        });
      }
    }
  }

  Widget _buildPlanCard(Plan plan) {
    final isSelected = _selectedPlan == plan.type;
    final isProcessing = _isProcessing && isSelected;
    final isCurrent = _currentPlan == plan.type;
    final isHighlighted = isSelected || isCurrent;

    return Card(
      elevation: isSelected ? 8 : 2,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(
            color: isHighlighted ? AppTheme.primaryColor : Colors.grey[300]!,
            width: isHighlighted ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Plan name
              Text(
                plan.name,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 4),
              Text(
                plan.description,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Colors.grey[600],
                    ),
              ),
              const SizedBox(height: 12),

              // Pricing. During the free beta no prices are shown.
              if (_isFreeBeta)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Free during beta',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: AppTheme.primaryColor,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                )
              else
                _buildPriceText(plan),
              const SizedBox(height: 12),

              // Features list
              ...plan.features.map((feature) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle, size: 16, color: Colors.green),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          feature,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                );
              }),

              const SizedBox(height: 12),

              // Select button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  // Off for every plan while one is being changed, so a
                  // double tap can't start two changes, and for the plan
                  // the user is already on.
                  onPressed: _isProcessing || isCurrent
                      ? null
                      : () => _selectPlan(plan.type),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isSelected
                        ? AppTheme.primaryColor
                        : Colors.grey[300],
                  ),
                  child: isProcessing
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Colors.white,
                            ),
                          ),
                        )
                      : Text(
                          isCurrent
                              ? 'Current plan'
                              : (isSelected ? 'Selected' : 'Choose Plan'),
                          style: TextStyle(
                            color: isSelected ? Colors.white : Colors.black,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPriceText(Plan plan) {
    final period = _periodFor(plan);
    final price = plan.getPrice(period);
    if (price <= 0) return const SizedBox.shrink();
    final amount = '\$${price.toStringAsFixed(0)}';
    final label =
        period == BillingPeriod.lifetime ? '$amount lifetime' : '$amount/month';
    final note = period != _selectedPeriod
        ? (period == BillingPeriod.monthly
            ? 'Monthly only'
            : 'One-time purchase only')
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: AppTheme.primaryColor,
                fontWeight: FontWeight.bold,
              ),
        ),
        if (note != null)
          Text(
            note,
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final plans = Plan.getAllPlans();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Select Your Plan'),
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Text(
              'Choose the plan that fits how you work',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              _isFreeBeta
                  ? 'CoverTrack is free during beta. You can switch plans anytime.'
                  : 'Switch or upgrade anytime. No long-term contracts.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.grey[600],
                  ),
            ),
            const SizedBox(height: 24),

            // Billing period toggle (not needed while everything is free)
            if (!_isFreeBeta)
              Center(
                child: SegmentedButton<BillingPeriod>(
                  segments: const <ButtonSegment<BillingPeriod>>[
                    ButtonSegment<BillingPeriod>(
                      value: BillingPeriod.monthly,
                      label: Text('Monthly'),
                    ),
                    ButtonSegment<BillingPeriod>(
                      value: BillingPeriod.lifetime,
                      label: Text('Lifetime'),
                    ),
                  ],
                  selected: <BillingPeriod>{_selectedPeriod},
                  onSelectionChanged: _isProcessing
                      ? null
                      : (newSelection) {
                          setState(() {
                            _selectedPeriod = newSelection.first;
                          });
                        },
                ),
              ),
            if (!_isFreeBeta) const SizedBox(height: 24),

            // Every plan is always listed, whatever the billing period.
            ...plans.map((plan) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: _buildPlanCard(plan),
              );
            }),

            // Footer message
            Container(
              margin: const EdgeInsets.only(top: 24),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.primaryColor.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppTheme.primaryColor.withValues(alpha: 0.25),
                ),
              ),
              // Wrap, not Row, so the button drops below the text on small
              // phones or with larger text instead of squashing it.
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    'Questions or problems? Send us a note.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            const BugReportScreen(title: 'Contact us'),
                      ),
                    ),
                    child: const Text('Contact support'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
