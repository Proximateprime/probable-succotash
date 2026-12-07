enum PlanType {
  hobbyist,
  soloProfessional,
  premiumSolo,
  largeIndividual,
  corporate,
}

enum BillingPeriod { monthly, lifetime }

class Plan {
  final PlanType type;
  final String name;
  final String description;
  final Map<BillingPeriod, double> pricing;
  final int maxMaps;
  final int maxUsers;
  final List<String> features;
  final bool hasARVoiceAnalytics;

  Plan({
    required this.type,
    required this.name,
    required this.description,
    required this.pricing,
    required this.maxMaps,
    required this.maxUsers,
    required this.features,
    this.hasARVoiceAnalytics = false,
  });

  double getPrice(BillingPeriod period) => pricing[period] ?? 0;

  static List<Plan> getAllPlans() => [
        Plan(
          type: PlanType.hobbyist,
          name: 'Hobbyist',
          description: 'Perfect for trying CoverTrack',
          pricing: {BillingPeriod.lifetime: 59},
          maxMaps: 1,
          maxUsers: 1,
          features: [
            '1 map',
            'GPS coverage tracking',
            'PDF proof reports',
            'In-app support',
          ],
        ),
        Plan(
          type: PlanType.soloProfessional,
          name: 'Solo Professional',
          description: 'For independent operators',
          pricing: {
            BillingPeriod.monthly: 19,
            BillingPeriod.lifetime: 229,
          },
          maxMaps: 999,
          maxUsers: 1,
          features: [
            'Unlimited standard maps',
            'Real-time GPS tracking',
            'PDF proof reports',
            'In-app support',
          ],
        ),
        Plan(
          type: PlanType.premiumSolo,
          name: 'Premium Solo',
          description: 'With advanced analytics',
          pricing: {
            BillingPeriod.monthly: 29,
            BillingPeriod.lifetime: 349,
          },
          maxMaps: 999,
          maxUsers: 1,
          features: [
            'Unlimited maps',
            'Advanced analytics dashboard',
            'AR zone view (coming soon)',
            'Voice navigation (coming soon)',
            'In-app support',
          ],
          hasARVoiceAnalytics: true,
        ),
        Plan(
          type: PlanType.largeIndividual,
          name: 'Large Land Individual',
          description: 'For massive properties',
          pricing: {
            BillingPeriod.monthly: 39,
            BillingPeriod.lifetime: 549,
          },
          maxMaps: 1,
          maxUsers: 1,
          features: [
            '1 very large map',
            'Custom boundary imports',
            'In-app support',
          ],
        ),
        Plan(
          type: PlanType.corporate,
          name: 'Corporate',
          description: 'For teams and fleets',
          pricing: {
            BillingPeriod.monthly: 149, // Base for up to 5 users
          },
          maxMaps: 999,
          maxUsers: 5,
          features: [
            'Up to 5 team members',
            'Unlimited maps',
            'Assign properties to your team',
            'Team analytics',
            'AR and voice (coming soon)',
          ],
          hasARVoiceAnalytics: true,
        ),
      ];

  static Plan? getPlanByType(PlanType type) {
    try {
      return getAllPlans().firstWhere((p) => p.type == type);
    } catch (e) {
      return null;
    }
  }
}
