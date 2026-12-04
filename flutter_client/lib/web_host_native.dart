import 'package:flutter/widgets.dart';

class WebHost extends StatelessWidget {
  const WebHost({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

class WebAdminSettings extends StatelessWidget {
  const WebAdminSettings({super.key});
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
