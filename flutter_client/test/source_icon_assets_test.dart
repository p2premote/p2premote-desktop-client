import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Packaged SVG icons decode with the client SVG renderer', () async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final icons =
        manifest.listAssets().where((asset) => asset.endsWith('.svg'));
    expect(icons, isNotEmpty);
    for (final icon in icons) {
      try {
        await SvgAssetLoader(icon).loadBytes(null);
      } catch (error) {
        fail('$icon: $error');
      }
    }
  });
}
