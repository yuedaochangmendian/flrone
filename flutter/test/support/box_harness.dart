// One test MethodChannel + event stream + BoxController, shared by the box_* suites.
import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const MethodChannel boxTestChannel = MethodChannel('test.box');

class BoxHarness {
  late StreamController<dynamic> events;
  late BoxController box;

  TestDefaultBinaryMessenger get messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void start() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: boxTestChannel, events: events.stream);
  }

  Future<void> stop() async {
    box.dispose();
    await events.close();
    messenger.setMockMethodCallHandler(boxTestChannel, null);
  }
}
