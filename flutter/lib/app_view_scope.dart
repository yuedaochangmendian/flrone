// The viewport scope every Prism page, sheet and dock branches on. Prism's
// `PrismApp` used to derive it from the window so an app could not forget it;
// upstream took that back out and FlClash's `AppViewScope` owns it instead,
// through the app's `builder`. This is the same owner on this side, shared by
// the app shell and the widget-test hosts so both stand on one scope.
import 'package:flrone/ui/ui.dart';

/// A phone is a view up to and including 600 dp wide, as FlClash's view modes
/// draw the line.
class AppViewScope extends StatelessWidget {
  const AppViewScope({super.key, required this.size, required this.child});

  final Size size;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ViewScope(size: size, isMobile: size.width <= 600, child: child);
}

/// Puts [child], the navigator a `PrismApp` hands its `builder`, under an
/// [AppViewScope] sized to the window.
Widget withAppViewScope(BuildContext context, Widget? child) => AppViewScope(
  size: MediaQuery.sizeOf(context),
  child: child ?? const SizedBox.shrink(),
);
