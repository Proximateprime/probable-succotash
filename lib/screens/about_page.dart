import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/app_theme.dart';
import '../widgets/app_ui.dart';
import 'bug_report_screen.dart';
import 'login_screen.dart';
import 'plan_selection_screen.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({Key? key}) : super(key: key);

  bool get _isAuthenticated =>
      Supabase.instance.client.auth.currentSession != null;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('About CoverTrack'),
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? AppTheme.pageBgDark
                : AppTheme.pageBgLight,
          ),
        ),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _buildHero(context),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 100,
                child: _buildProblemSection(context),
              ),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 180,
                child: _buildSolutionSection(context),
              ),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 260,
                child: _buildAudienceSection(context),
              ),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 340,
                child: _buildBetaSection(context),
              ),
              const SizedBox(height: 20),
              _animatedSection(
                delayMs: 420,
                child: _buildCtas(context, colorScheme),
              ),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 500,
                child: _buildSupportSection(context),
              ),
              const SizedBox(height: 16),
              _animatedSection(
                delayMs: 580,
                child: _buildLegalSection(context),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _animatedSection({required int delayMs, required Widget child}) {
    return child
        .animate()
        .fadeIn(delay: Duration(milliseconds: delayMs), duration: 360.ms)
        .slideY(
          begin: 0.08,
          end: 0,
          delay: Duration(milliseconds: delayMs),
          duration: 360.ms,
        );
  }

  Widget _buildHero(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? AppTheme.heroGradientDark
              : AppTheme.heroGradientLight,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 24,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              'Built for operators who need proof, not guesswork',
              style: GoogleFonts.roboto(
                color: Colors.white,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Precise coverage tracking and proof, built for pros',
            style: GoogleFonts.roboto(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              height: 1.08,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Catch missed spots, cut down on overlap, and give clients and bosses clear proof of the work. All from your phone.',
            style: GoogleFonts.roboto(
              fontSize: 16,
              height: 1.45,
              color: Colors.white.withValues(alpha: 0.92),
            ),
          ),
          const SizedBox(height: 22),
          // IntrinsicHeight + stretch keeps the three tiles the same height.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _heroMetric(
                    label: 'Coverage',
                    value: 'Live map',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _heroMetric(
                    label: 'Proof',
                    value: 'PDF + Map',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _heroMetric(
                    label: 'Setup',
                    value: 'Your phone',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroMetric({required String label, required String value}) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: GoogleFonts.roboto(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          // One line, shrunk to fit, so a narrow tile never splits the word.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              label,
              maxLines: 1,
              style: GoogleFonts.roboto(
                color: Colors.white70,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProblemSection(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(
            context,
            icon: Icons.warning_amber_rounded,
            title: 'The problem',
          ),
          const SizedBox(height: 14),
          Text(
            'Even great technicians overlap passes and miss strips. That wastes product, risks callbacks, and leaves weak proof like screenshots or photos.',
            style: GoogleFonts.roboto(
              fontSize: 16,
              height: 1.5,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.92),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSolutionSection(BuildContext context) {
    final items = [
      const _SolutionItem(
        icon: Icons.map_outlined,
        title: 'Set up a property map once, then track coverage live with GPS and your spray width',
      ),
      const _SolutionItem(
        icon: Icons.visibility_outlined,
        title: 'See treated areas on the map and fix misses before you leave the job',
      ),
      const _SolutionItem(
        icon: Icons.description_outlined,
        title: 'Create clean, timestamped proof PDFs with the path map and percent covered',
      ),
      const _SolutionItem(
        icon: Icons.savings_outlined,
        title: 'Spot overlap so you can use less product on the next job',
      ),
      const _SolutionItem(
        icon: Icons.agriculture_outlined,
        title: 'Works with backpack sprayers, push mowers and small tractors. No extra hardware needed',
      ),
    ];

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(
            context,
            icon: Icons.verified_outlined,
            title: 'What CoverTrack does',
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 700;
              if (!isWide) {
                return Column(
                  children: items
                      .map(
                        (item) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _solutionCard(context, item),
                        ),
                      )
                      .toList(),
                );
              }

              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: items
                    .map(
                      (item) => SizedBox(
                        width: (constraints.maxWidth - 12) / 2,
                        child: _solutionCard(context, item),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _solutionCard(BuildContext context, _SolutionItem item) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(item.icon, color: colorScheme.primary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              item.title,
              style: GoogleFonts.roboto(
                fontSize: 15,
                height: 1.45,
                fontWeight: FontWeight.w500,
                color: colorScheme.onSurface.withValues(alpha: 0.92),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAudienceSection(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(
            context,
            icon: Icons.groups_outlined,
            title: 'Who it\'s for',
          ),
          const SizedBox(height: 14),
          Text(
            'Made for independent lawn and pest pros, small farmers, and owners of large properties who want pro results without enterprise software.',
            style: GoogleFonts.roboto(
              fontSize: 16,
              height: 1.5,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.92),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBetaSection(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isAuthenticated = _isAuthenticated;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(
            context,
            icon: Icons.rocket_launch_outlined,
            title: 'Free during beta',
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              'Free during beta. Every plan is open while we test and improve CoverTrack.',
              style: GoogleFonts.roboto(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => isAuthenticated
                      ? PlanSelectionScreen(onPlanSelected: () {})
                      : const LoginScreen(startInSignUpMode: true),
                ),
              );
            },
            icon: const Icon(Icons.arrow_forward, size: 18),
            label: Text(
              'See the plans',
              style: GoogleFonts.roboto(
                fontSize: 15,
                color: colorScheme.secondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCtas(BuildContext context, ColorScheme colorScheme) {
    final isAuthenticated = _isAuthenticated;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ready to tighten coverage, reduce waste, and prove the job was done right?',
            style: GoogleFonts.roboto(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              height: 1.25,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 16),
          AppPrimaryButton(
            label: isAuthenticated ? 'Choose a plan' : 'Get started free',
            icon: Icons.arrow_forward,
            onPressed: () {
              if (isAuthenticated) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PlanSelectionScreen(onPlanSelected: () {}),
                  ),
                );
                return;
              }
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const LoginScreen(startInSignUpMode: true),
                ),
              );
            },
          ),
          if (!isAuthenticated) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LoginScreen(),
                    ),
                  );
                },
                icon: Icon(Icons.login, color: colorScheme.onSurface),
                label: const Text('Sign in'),
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const BugReportScreen(),
                  ),
                );
              },
              icon: Icon(Icons.bug_report_outlined, color: colorScheme.error),
              label: Text(
                'Report a bug',
                style: TextStyle(color: colorScheme.error),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSupportSection(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(
            context,
            icon: Icons.support_agent_outlined,
            title: 'Support and info',
          ),
          const SizedBox(height: 16),
          Text(
            'Version 1.0.0',
            style: GoogleFonts.roboto(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 16),
          _linkRow(
            context,
            icon: Icons.support_agent_outlined,
            label: 'Contact support',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const BugReportScreen(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _linkRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: GoogleFonts.roboto(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.primary,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: 20,
              color: colorScheme.onSurface.withValues(alpha: 0.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegalSection(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        children: [
          Text(
            'CoverTrack is built with Flutter, Supabase, turf.dart, '
            'geolocator, flutter_map, and other open-source libraries.',
            textAlign: TextAlign.center,
            style: GoogleFonts.roboto(
              fontSize: 13,
              height: 1.5,
              color: colorScheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '© ${DateTime.now().year} CoverTrack. All rights reserved.',
            textAlign: TextAlign.center,
            style: GoogleFonts.roboto(
              fontSize: 12,
              color: colorScheme.onSurface.withValues(alpha: 0.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(
    BuildContext context, {
    required IconData icon,
    required String title,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: colorScheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, color: colorScheme.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            title,
            style: GoogleFonts.roboto(
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}

class _SolutionItem {
  const _SolutionItem({
    required this.icon,
    required this.title,
  });

  final IconData icon;
  final String title;
}


