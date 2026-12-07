import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../models/property_model.dart';
import '../services/supabase_service.dart';
import 'outer_boundary_draw_screen.dart';
import 'package:covertrack/screens/setup_boundary_screen.dart';

class WalkBoundarySetupScreen extends StatefulWidget {
  const WalkBoundarySetupScreen({
    Key? key,
    required this.property,
    required this.onSaved,
  }) : super(key: key);

  final Property property;
  /// Refreshes the property after a boundary was saved.
  final Future<void> Function() onSaved;

  @override
  State<WalkBoundarySetupScreen> createState() => _WalkBoundarySetupScreenState();
}

class _WalkBoundarySetupScreenState extends State<WalkBoundarySetupScreen> {
  bool _saving = false;

  // Option 1: GPS walk using the full SetupBoundaryScreen wizard.
  // The wizard saves, calls onSaved and closes itself with `true`.
  Future<void> _openGpsWalk() async {
    if (!mounted) return;
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SetupBoundaryScreen(
          property: widget.property,
          onSaved: widget.onSaved,
        ),
      ),
    );
    if (!mounted || result != true) return;
    Navigator.of(context).pop(true);
  }

  // Option 2: tap two diagonal corners to make a rectangle.
  Future<void> _openBoxBoundary() async {
    if (!mounted) return;
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BoxBoundaryDrawScreen(
          property: widget.property,
          onBoundarySaved: _saveOuterBoundary,
        ),
      ),
    );
    await _finishIfSaved(result);
  }

  // Option 3: tap-to-draw polygon (kept for power users).
  Future<void> _openTapDraw() async {
    if (!mounted) return;
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => OuterBoundaryDrawScreen(
          property: widget.property,
          onBoundarySaved: _saveOuterBoundary,
        ),
      ),
    );
    await _finishIfSaved(result);
  }

  /// Draw screens close with `true` only after a successful save. Cancel or
  /// the back button leave this chooser open.
  Future<void> _finishIfSaved(bool? result) async {
    if (!mounted || result != true) return;
    try {
      await widget.onSaved();
    } catch (_) {
      // Saved already; a failed refresh is picked up on the next load.
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  /// Throws on failure (with a friendly message from the service) so the
  /// draw screen stays open and shows it.
  Future<void> _saveOuterBoundary(
    List<LatLng>? boundaryPoints, {
    List<LatLng>? rawCorners,
    double? bufferFeet,
  }) async {
    final supabase = context.read<SupabaseService>();

    // Only an explicit null clears the boundary. A ring that is too short is
    // a mistake, and must never wipe the saved boundary.
    if (boundaryPoints == null) {
      await supabase.updateOuterBoundary(
        propertyId: widget.property.id,
        outerBoundary: null,
      );
      return;
    }
    if (boundaryPoints.length < 4) {
      throw Exception('A boundary needs at least 3 corners.');
    }

    await supabase.updateOuterBoundary(
      propertyId: widget.property.id,
      outerBoundary: buildOuterBoundaryGeoJson(
        boundaryPoints,
        rawCorners: rawCorners,
        bufferFeet: bufferFeet,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Set up boundary')),
      // Scrolls so the three options fit small phones with large text.
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Choose how you want to define the outer property boundary.',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 20),
            // ── Option 1: Walk GPS perimeter ─────────────────────────────
            _BoundaryOptionCard(
              icon: Icons.directions_walk,
              title: 'Walked GPS perimeter',
              subtitle: 'Walk around the property edge while GPS records the boundary.',
              color: const Color(0xFF2E7D32),
              onTap: _saving
                  ? null
                  : () async {
                      setState(() => _saving = true);
                      try {
                        await _openGpsWalk();
                      } finally {
                        if (mounted) setState(() => _saving = false);
                      }
                    },
            ),
            const SizedBox(height: 12),
            // ── Option 2: Box / property boundary ────────────────────────
            _BoundaryOptionCard(
              icon: Icons.crop_square_outlined,
              title: 'Box or property boundary',
              subtitle:
                  'Tap two diagonal corners on the satellite map to define a rectangle.',
              color: const Color(0xFF1565C0),
              onTap: _saving
                  ? null
                  : () async {
                      setState(() => _saving = true);
                      try {
                        await _openBoxBoundary();
                      } finally {
                        if (mounted) setState(() => _saving = false);
                      }
                    },
            ),
            const SizedBox(height: 12),
            // ── Option 3: Manual tap-draw (advanced) ────────────────────
            _BoundaryOptionCard(
              icon: Icons.edit_location_alt_outlined,
              title: 'Manual tap draw',
              subtitle: 'Tap individual points on the map to trace any boundary shape.',
              color: const Color(0xFF6A1B9A),
              onTap: _saving
                  ? null
                  : () async {
                      setState(() => _saving = true);
                      try {
                        await _openTapDraw();
                      } finally {
                        if (mounted) setState(() => _saving = false);
                      }
                    },
            ),
            if (_saving) ...[const SizedBox(height: 16), const Center(child: CircularProgressIndicator())],
          ],
        ),
      ),
    );
  }
}

// ── Helper card widget ─────────────────────────────────────────────────────────
class _BoundaryOptionCard extends StatelessWidget {
  const _BoundaryOptionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDisabled = onTap == null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            border: Border.all(
              color: isDisabled ? Colors.grey.shade300 : color.withValues(alpha: 0.6),
            ),
            borderRadius: BorderRadius.circular(14),
            color: isDisabled
                ? Theme.of(context).disabledColor.withValues(alpha: 0.06)
                : color.withValues(alpha: 0.07),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isDisabled
                      ? Colors.grey.shade300
                      : color.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: isDisabled ? Colors.grey : color),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: isDisabled ? Colors.grey : null,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: isDisabled
                                ? Theme.of(context).disabledColor
                                : Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: isDisabled ? Colors.grey.shade300 : color,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
