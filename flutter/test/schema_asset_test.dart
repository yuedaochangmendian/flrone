import 'package:flrone/ui/json/engine/schema_document.dart';
import 'package:flrone/ui/json/engine/schema_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the bundled schema asset is readable by SchemaStore', () async {
    final document = await SchemaStore.load();
    expect(
      document,
      isNotNull,
      reason: 'assets/schema/sing-box.json must load',
    );
    final defs = SchemaDocument.obj(document!.root[r'$defs']);
    expect(defs, isNotNull);
    expect(defs!.containsKey('DNS'), isTrue);
    expect(defs.containsKey('DNSServer'), isTrue);
  });
}
