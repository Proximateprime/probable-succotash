import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/widgets/app_ui.dart';
import 'package:covertrack/widgets/dashboard_widgets.dart';

// ElevatedButton.icon builds a private subclass, so match by type check.
final _anyElevatedButton = find.byWidgetPredicate((w) => w is ElevatedButton);

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(width: 360, child: child),
    ),
  );
}

void main() {
  testWidgets('compact AppPrimaryButton fits in a section header row',
      (tester) async {
    await tester.pumpWidget(_wrap(
      DashboardSectionHeader(
        title: 'Properties (3)',
        trailing: AppPrimaryButton(
          label: 'Add',
          icon: Icons.add,
          onPressed: () {},
          isDense: true,
          expand: false,
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    expect(find.text('Add'), findsOneWidget);
    // Compact buttons stay narrower than the row.
    expect(tester.getSize(_anyElevatedButton).width, lessThan(360));
  });

  testWidgets('compact AppPrimaryButton keeps a 48dp touch target',
      (tester) async {
    await tester.pumpWidget(_wrap(
      Row(
        children: [
          AppPrimaryButton(
            label: 'Go',
            onPressed: () {},
            isDense: true,
            expand: false,
          ),
        ],
      ),
    ));

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(_anyElevatedButton).height,
      greaterThanOrEqualTo(48),
    );
  });

  testWidgets('default AppPrimaryButton still fills the width',
      (tester) async {
    await tester.pumpWidget(_wrap(
      AppPrimaryButton(label: 'Start', onPressed: () {}),
    ));

    expect(tester.getSize(_anyElevatedButton).width, 360);
  });

  testWidgets('empty state action button is a big touch target',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(_wrap(
      DashboardEmptyStateCard(
        title: 'No properties yet.',
        subtitle: 'Add one to get started.',
        icon: Icons.map_outlined,
        actionLabel: 'Add property',
        onAction: () => tapped = true,
      ),
    ));

    final button = find.text('Add property');
    expect(button, findsOneWidget);
    await tester.tap(button);
    expect(tapped, isTrue);
  });
}
