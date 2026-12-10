import 'dart:io';

import 'package:print3d_server_contract/src/package_info.dart';
import 'package:test/test.dart';

void main() {
  test('package version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('name: $packageName'));
    expect(pubspec, contains('version: $packageVersion'));
  });
}
