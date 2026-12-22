import '../widgets.dart';
import 'notification_rows.dart';

/// The notification's own page. These rows sat under Appearance because upstream
/// groups them there (`settings_appearance.xml`), but what they configure is the
/// service notification, not how the app looks — so they stand at the same level
/// as the other settings pages.
class NotificationPage extends StatelessWidget {
  const NotificationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BoxPage(
      title: 'Notification',
      children: [
        generateSection(
          items: [
            const NotificationPermissionRow(),
            const SettingToggle(
              'Show group name in the notification',
              'showGroupInNotification',
              restart: false,
            ),
            const SettingToggle(
              'Show direct speed',
              'showDirectSpeed',
              restart: false,
            ),
            const NotificationActionsSetting(),
            // The OEM keep-alive switch (Bettbox's high-priority channel); the
            // row confirms before it raises the notification's importance.
            const NotificationHighPrioritySetting(),
          ],
        ),
      ],
    );
  }
}
