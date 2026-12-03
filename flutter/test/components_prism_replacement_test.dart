import 'package:flrone/components/configuration_card.dart';
import 'package:flrone/components/form.dart';
import 'package:flrone/components/palette.dart';
import 'package:flrone/components/record.dart';
import 'package:flrone/components/start_toggle.dart';
import 'package:flrone/ui/ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  testWidgets('ExpireChip uses the Prism tooltip', (tester) async {
    await tester.pumpWidget(
      TestApp(
        child: Center(child: ExpireChip(expire: DateTime(2030, 1, 1))),
      ),
    );
    await tester.pump();

    expect(find.byType(Tooltip), findsOneWidget);
    expect(find.byTooltip('Expire time'), findsOneWidget);
    expect(find.text('2030-01-01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('StartToggle keeps its press state in PressRegion', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      TestApp(
        child: Center(
          child: StartToggle(
            size: 64,
            enabled: true,
            running: false,
            suspended: false,
            onTap: () => taps++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PressRegion), findsOneWidget);
    await tester.tap(find.byType(StartToggle));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RecordListItem taps through the Prism list row', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      TestApp(
        child: Center(
          child: RecordListItem(
            header: const Text('header'),
            body: const Text('body'),
            onTap: () => tapped = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PressSurface), findsOneWidget);
    await tester.tap(find.text('header'));
    await tester.pumpAndSettle();
    expect(tapped, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('FormRowTextField stays a borderless Prism field', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'initial');
    addTearDown(controller.dispose);
    var changed = '';
    await tester.pumpWidget(
      TestApp(
        child: Center(
          child: SizedBox(
            width: 180,
            child: FormRowTextField(
              controller: controller,
              hintText: 'hint',
              onChanged: (value) => changed = value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('hint'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'changed');
    await tester.pump();
    expect(changed, 'changed');
    expect(controller.text, 'changed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Palette sliders drive the Prism Slider shape', (tester) async {
    final controller = ValueNotifier<Color>(const Color(0xFF3366CC));
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestApp(
        child: Center(
          child: SizedBox(width: 280, child: Palette(controller: controller)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sliders'));
    await tester.pumpAndSettle();

    final sliders = find.byType(Slider);
    expect(sliders, findsNWidgets(3));
    final before = controller.value;
    await tester.drag(sliders.first, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(controller.value, isNot(before));
    expect(tester.takeException(), isNull);
  });
}
