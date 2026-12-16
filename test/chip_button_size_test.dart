import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/bar_button.dart';
import 'package:duanju_app/ui/widgets/glass.dart';
import 'package:duanju_app/ui/widgets/page_header.dart';
import 'support/fakes.dart';

void main() {
  testWidgets('phone chips and round buttons keep size', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: Scaffold(
            appBar: AppBar(
              leading: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: GlassCircleButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: '返回',
                  onPressed: () {},
                ),
              ),
              actions: [
                GlassCircleButton(
                  icon: Icons.refresh_rounded,
                  tooltip: '刷新',
                  onPressed: () {},
                ),
              ],
            ),
            body: Column(
              children: [
                PageHeader(
                  title: 'TMDB',
                  onBack: () {},
                  actions: [
                    BarButton(
                      icon: Icons.visibility_rounded,
                      tooltip: '眼',
                      onPressed: () {},
                    ),
                    BarButton(
                      icon: Icons.search_rounded,
                      tooltip: '搜',
                      onPressed: () {},
                    ),
                  ],
                ),
                Row(
                  children: [
                    GlassChip(label: '受欢迎', selected: true, onTap: () {}),
                    GlassChip(label: '最高评分', selected: false, onTap: () {}),
                  ],
                ),
                Wrap(
                  children: [
                    ActionChip(
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      label: const Text('动作'),
                      onPressed: () {},
                    ),
                    ChoiceChip(
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      label: const Text('白色'),
                      selected: true,
                      onSelected: (_) {},
                    ),
                    FilterChip(
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      label: const Text('站源'),
                      selected: false,
                      onSelected: (_) {},
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    for (final finder in [
      find.byType(GlassSurface),
      find.descendant(
        of: find.byType(BarButton),
        matching: find.byType(IconButton),
      ),
    ]) {
      for (final element in finder.evaluate()) {
        final size = tester.getSize(find.byWidget(element.widget));
        // ignore: avoid_print
        print('${element.widget.runtimeType} $size');
        expect(size.width, size.height, reason: 'round button stretched');
      }
    }
    for (final type in [ActionChip, ChoiceChip, FilterChip]) {
      print(type.toString() + tester.getSize(find.byType(type)).toString()); expect(tester.getSize(find.byType(type)).height, lessThanOrEqualTo(34));
    }
    for (final element in find.byType(GlassChip).evaluate()) {
      final size = tester.getSize(find.byWidget(element.widget));
      // ignore: avoid_print
      print('GlassChip $size');
      expect(size.height, 32);
    }
  });
}
