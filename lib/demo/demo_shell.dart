import 'package:flutter/material.dart';

import 'demo_location.dart';

/// Colors from the portfolio site, so the demo reads as part of it.
class _Site {
  static const bg = Color(0xFF07080D);
  static const bg2 = Color(0xFF0E1018);
  static const ink = Color(0xFFF3F4F8);
  static const soft = Color(0xFFA3A9BA);
  static const line = Color(0xFF1D2130);
  static const blue = Color(0xFF5B7BFF);
  static const coral = Color(0xFFFF6B57);
  static const green = Color(0xFF5BD68A);
  static const glow = Color(0xFF151C44);
}

enum DemoView { phone, app }

/// The frame around the real app in the web demo: a top bar with the
/// Phone view / App view switch, and the phone itself.
class DemoShell extends StatefulWidget {
  const DemoShell({
    super.key,
    required this.app,
    required this.location,
    required this.placedAtVisitor,
  });

  /// The real CoverTrack app.
  final Widget app;
  final DemoLocationPlatform location;

  /// True when the demo yard sits at the visitor's real position.
  final bool placedAtVisitor;

  @override
  State<DemoShell> createState() => _DemoShellState();
}

class _DemoShellState extends State<DemoShell> {
  // One key, so the app keeps its screen and data when the view switches.
  final GlobalKey _appKey = GlobalKey();
  DemoView? _view;

  static const _phoneSize = Size(390, 844);
  static const _narrowWidth = 720.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final narrow = media.size.width < _narrowWidth;
    // Phone view on a computer, the app itself on a phone.
    final view = narrow ? DemoView.app : (_view ?? DemoView.phone);

    final app = KeyedSubtree(key: _appKey, child: widget.app);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: DefaultTextStyle(
        style: const TextStyle(
          color: _Site.ink,
          fontSize: 14,
          height: 1.35,
          decoration: TextDecoration.none,
        ),
        child: ColoredBox(
          color: _Site.bg,
          child: Column(
            children: [
              _TopBar(
                view: view,
                showViewSwitch: !narrow,
                onView: (v) => setState(() => _view = v),
                location: widget.location,
              ),
              Expanded(
                child: view == DemoView.app
                    ? MediaQuery(
                        // The bar above takes the top inset.
                        data: media.removePadding(removeTop: true),
                        child: app,
                      )
                    : _PhoneStage(
                        phoneSize: _phoneSize,
                        side: media.size.width >= 1080
                            ? _SidePanel(
                                location: widget.location,
                                placedAtVisitor: widget.placedAtVisitor,
                              )
                            : null,
                        child: app,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.view,
    required this.showViewSwitch,
    required this.onView,
    required this.location,
  });

  final DemoView view;
  final bool showViewSwitch;
  final ValueChanged<DemoView> onView;
  final DemoLocationPlatform location;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final top = media.padding.top;
    final roomy = media.size.width >= 480;
    return Container(
      padding: EdgeInsets.fromLTRB(16, top + 10, 16, 10),
      decoration: const BoxDecoration(
        color: _Site.bg2,
        border: Border(bottom: BorderSide(color: _Site.line)),
      ),
      child: Row(
        children: [
          const Flexible(
            child: Text(
              'CoverTrack',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (roomy) ...[
            const SizedBox(width: 10),
            const _Pill(text: 'Live demo', color: _Site.coral),
          ],
          const Spacer(),
          if (showViewSwitch) ...[
            _Segmented<DemoView>(
              value: view,
              options: const {
                DemoView.phone: 'Phone view',
                DemoView.app: 'App view',
              },
              onChanged: onView,
            ),
            const SizedBox(width: 12),
          ],
          _GpsSwitch(location: location, compact: !showViewSwitch),
        ],
      ),
    );
  }
}

class _GpsSwitch extends StatelessWidget {
  const _GpsSwitch({required this.location, required this.compact});

  final DemoLocationPlatform location;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (!location.realLocationAllowed) {
      // Location is off, so the demo walks the yard for you.
      return _Pill(
        text: compact ? 'Simulated' : 'Simulated walk',
        color: _Site.soft,
      );
    }
    return ValueListenableBuilder<DemoGpsMode>(
      valueListenable: location.mode,
      builder: (context, mode, _) => _Segmented<DemoGpsMode>(
        value: mode,
        options: {
          DemoGpsMode.simulated: compact ? 'Sim' : 'Simulated walk',
          DemoGpsMode.real: compact ? 'GPS' : 'My GPS',
        },
        onChanged: (m) => location.mode.value = m,
      ),
    );
  }
}

/// Centers a phone-sized frame and scales it to fit the window.
class _PhoneStage extends StatelessWidget {
  const _PhoneStage({
    required this.phoneSize,
    required this.child,
    this.side,
  });

  final Size phoneSize;
  final Widget child;
  final Widget? side;

  static const _bezel = 12.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final frameSize = Size(
      phoneSize.width + _bezel * 2,
      phoneSize.height + _bezel * 2,
    );

    final phone = FittedBox(
      fit: BoxFit.contain,
      child: SizedBox.fromSize(
        size: frameSize,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF0B0C12),
            borderRadius: BorderRadius.circular(58),
            border: Border.all(color: const Color(0xFF2A2F42), width: 1.5),
            boxShadow: const [
              BoxShadow(
                color: Color(0x665B7BFF),
                blurRadius: 90,
                spreadRadius: -30,
              ),
              BoxShadow(
                color: Color(0xAA000000),
                blurRadius: 40,
                offset: Offset(0, 24),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(_bezel),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(46),
              child: Stack(
                children: [
                  MediaQuery(
                    data: media.copyWith(
                      size: phoneSize,
                      padding: const EdgeInsets.only(top: 50, bottom: 30),
                      viewPadding: const EdgeInsets.only(top: 50, bottom: 30),
                      viewInsets: EdgeInsets.zero,
                    ),
                    child: SizedBox.fromSize(size: phoneSize, child: child),
                  ),
                  // Status bar and camera, drawn over the app as on a phone.
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(child: _StatusBar()),
                  ),
                  // Home indicator.
                  Positioned(
                    bottom: 8,
                    left: phoneSize.width / 2 - 66,
                    child: IgnorePointer(
                      child: Container(
                        width: 132,
                        height: 5,
                        decoration: BoxDecoration(
                          color: const Color(0x99000000),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.6),
          radius: 1.1,
          colors: [_Site.glow, _Site.bg],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: LayoutBuilder(
          builder: (context, box) {
            const gap = 64.0;
            const sideWidth = 340.0;
            final sideRoom = side == null ? 0.0 : gap + sideWidth;
            // As tall as fits, never wider than the room beside the panel.
            var h = box.maxHeight.clamp(0.0, frameSize.height);
            var w = h * frameSize.width / frameSize.height;
            final maxW = (box.maxWidth - sideRoom).clamp(0.0, double.infinity);
            if (w > maxW) {
              w = maxW;
              h = w * frameSize.height / frameSize.width;
            }
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(width: w, height: h, child: phone),
                if (side != null) ...[
                  const SizedBox(width: gap),
                  SizedBox(width: sideWidth, child: side),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar();

  @override
  Widget build(BuildContext context) {
    final now = TimeOfDay.now();
    final hour = now.hourOfPeriod == 0 ? 12 : now.hourOfPeriod;
    final time = '$hour:${now.minute.toString().padLeft(2, '0')}';
    return SizedBox(
      height: 50,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            left: 34,
            top: 17,
            child: Text(
              time,
              style: const TextStyle(
                color: Colors.black,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                shadows: [Shadow(color: Colors.white, blurRadius: 6)],
              ),
            ),
          ),
          Positioned(
            top: 11,
            child: Container(
              width: 120,
              height: 34,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
          const Positioned(
            right: 30,
            top: 18,
            child: Row(
              children: [
                Icon(Icons.signal_cellular_alt, size: 16, color: Colors.black),
                SizedBox(width: 4),
                Icon(Icons.wifi, size: 16, color: Colors.black),
                SizedBox(width: 4),
                Icon(Icons.battery_full, size: 18, color: Colors.black),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What to try, beside the phone on wide screens.
class _SidePanel extends StatelessWidget {
  const _SidePanel({required this.location, required this.placedAtVisitor});

  final DemoLocationPlatform location;
  final bool placedAtVisitor;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Proof of every pass.',
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w900,
            height: 1.05,
            letterSpacing: -0.8,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'CoverTrack maps where a sprayer actually went, warns before a '
          'no-spray zone, and turns the job into a coverage report.',
          style: TextStyle(color: _Site.soft, fontSize: 15),
        ),
        const SizedBox(height: 22),
        _Step(
          n: '1',
          text: placedAtVisitor
              ? 'Open "Your spot". The demo yard is drawn where you are.'
              : 'Open "Your spot", a sample yard. Allow location next time '
                  'to put it where you are.',
        ),
        const _Step(
          n: '2',
          text: 'Start a job. The phone walks the yard and paints coverage '
              'as it goes, and stops spraying over the flower bed.',
        ),
        const _Step(
          n: '3',
          text: 'Finish the job to see coverage, overlap and the report. '
              'The park lawn has a finished job to look at too.',
        ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _Site.bg2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _Site.line),
          ),
          child: const Row(
            children: [
              Icon(Icons.lock_outline, size: 16, color: _Site.green),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Sample data only. No sign-in, and nothing you do is saved.',
                  style: TextStyle(color: _Site.soft, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.n, required this.text});

  final String n;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: _Site.blue,
              shape: BoxShape.circle,
            ),
            child: Text(
              n,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _Segmented<T> extends StatelessWidget {
  const _Segmented({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _Site.bg,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: _Site.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in options.entries)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChanged(entry.key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: entry.key == value ? _Site.blue : Colors.transparent,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    entry.value,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: entry.key == value ? _Site.ink : _Site.soft,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
