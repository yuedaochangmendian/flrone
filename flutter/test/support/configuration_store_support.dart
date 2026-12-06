// Row builders shared by the configuration_store_* suites.

import 'package:flrone/data/configuration_store.dart';

const profilesPath = '/app/files/documents/profiles.json';

NodeRow profileRow(int id, {int gid = 1, int order = 0, String type = 'vmess'}) =>
    NodeRow(
      id: id,
      type: type,
      name: 'node-$id',
      gid: gid,
      userOrder: order,
      outboundJson: '{"tag":"node-$id","type":"$type"}',
      latency: 120,
      latencyAt: 1700000000,
      dlSpeed: '10Mbps',
      rx: 100,
      tx: 200,
    );

ConfigurationRow groupRow(
  int id, {
  String name = '',
  String url = '',
  int order = 0,
}) => ConfigurationRow(
  id: id,
  name: name,
  url: url,
  displayOrder: order,
  subOptionsJson: '{"update_interval":60}',
  subMetadataJson: '{"valid":true,"total":1000}',
);
