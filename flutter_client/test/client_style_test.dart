import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/desktop_device_panel.dart';
import 'package:p2premote_client/ui_preferences.dart';

TextStyle renderedStyle(WidgetTester tester, String text) => tester
    .widget<RichText>(find
        .descendant(of: find.text(text), matching: find.byType(RichText))
        .first)
    .text
    .style!;

void main() {
  testWidgets(
      'Desktop text and input hints keep the original font hierarchy across themes',
      (tester) async {
    for (final dark in [false, true]) {
      await tester.pumpWidget(MaterialApp(
          theme: clientTheme(dark ? Brightness.dark : Brightness.light,
              mobile: false),
          home: Scaffold(
              body: Builder(
                  builder: (context) => Column(children: [
                        const Text('正文 / Body'),
                        Text('说明 / Caption',
                            style: Theme.of(context).textTheme.bodySmall),
                        const TextField(
                            decoration:
                                InputDecoration(hintText: '输入邮箱 / Email')),
                      ])))));
      await tester.pumpAndSettle();
      final body = renderedStyle(tester, '正文 / Body');
      expect(body.fontFamily, 'Segoe UI Variable');
      expect(body.fontFamilyFallback,
          containsAllInOrder(['Segoe UI', 'Microsoft YaHei']));
      expect(body.fontSize, 14);
      expect(body.fontWeight, FontWeight.w400);
      expect(body.letterSpacing, 0);
      expect(body.color, Color(dark ? 0xfff5f5f5 : 0xff1a1a1a));
      final caption = renderedStyle(tester, '说明 / Caption');
      expect(caption.fontSize, 12);
      expect(caption.color, Color(dark ? 0xffc7c7c7 : 0xff5b5b5b));
      final hint = renderedStyle(tester, '输入邮箱 / Email');
      expect(hint.fontSize, 14);
      expect(hint.color, Color(dark ? 0xffa0a0a0 : 0xff767676));
    }
  });

  testWidgets(
      'Desktop buttons render primary secondary hover and disabled colors',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.dark, mobile: false),
        home: Scaffold(
            body: Column(children: [
          FilledButton(onPressed: () {}, child: const Text('连接')),
          OutlinedButton(onPressed: () {}, child: const Text('刷新')),
          const FilledButton(onPressed: null, child: Text('不可用')),
        ]))));
    await tester.pumpAndSettle();
    expect(renderedStyle(tester, '连接').color, const Color(0xff0b1f2a));
    expect(renderedStyle(tester, '连接').fontWeight, FontWeight.w600);
    expect(renderedStyle(tester, '刷新').color, const Color(0xfff5f5f5));
    expect(renderedStyle(tester, '刷新').fontWeight, FontWeight.w400);
    expect(renderedStyle(tester, '不可用').color, const Color(0xffa6a6a6));
    final button = find.widgetWithText(FilledButton, '连接');
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getCenter(button));
    await tester.pumpAndSettle();
    final material = tester.widget<Material>(
        find.descendant(of: button, matching: find.byType(Material)).first);
    expect(material.color, const Color(0xff7bd7ff));
    await pointer.removePointer();
  });

  testWidgets('Device actions and dialogs keep their own text styles',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.dark, mobile: false),
        home: Scaffold(
            body: Column(children: [
          const ActionTile(label: '建立隧道', primary: true),
          ActionTile(label: '复制虚拟 IP', subtitle: '100.64.1.2', onTap: () {}),
          const AlertDialog(title: Text('设置设备别名'), content: Text('别名说明')),
        ]))));
    await tester.pumpAndSettle();
    expect(renderedStyle(tester, '建立隧道').color, const Color(0xff0b1f2a));
    expect(renderedStyle(tester, '建立隧道').fontWeight, FontWeight.w500);
    expect(
        tester
            .widget<Opacity>(find
                .descendant(
                    of: find.widgetWithText(ActionTile, '建立隧道'),
                    matching: find.byType(Opacity))
                .first)
            .opacity,
        .45);
    expect(renderedStyle(tester, '100.64.1.2').fontFamily, 'Cascadia Code');
    expect(renderedStyle(tester, '设置设备别名').fontSize, 16);
    expect(renderedStyle(tester, '别名说明').fontSize, 14);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sidebar navigation tooltips appear only when collapsed',
      (tester) async {
    sidebarCollapsed.value = false;
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light, mobile: false),
        home: Scaffold(
            body: Row(children: [
          WorkspaceNavigation(selected: 0, onSelect: (_) {}),
          const Expanded(child: SizedBox()),
        ]))));
    await tester.pumpAndSettle();
    // 展开态：导航项直接显示文字标签，不再包裹冗余 Tooltip；
    // 仅侧栏开关自身保留 Tooltip。
    expect(find.text('My devices'), findsOneWidget);
    expect(find.text('Collapse sidebar'), findsOneWidget);
    expect(find.byType(Tooltip), findsOneWidget);
    sidebarCollapsed.value = true;
    await tester.pumpAndSettle();
    // 收起态：导航仅剩图标，三个导航项与侧栏开关都启用 Tooltip。
    expect(find.text('My devices'), findsNothing);
    expect(find.byType(Tooltip), findsNWidgets(4));
    await tester.pumpWidget(const SizedBox());
    sidebarCollapsed.value = false;
  });
}
