// The speed-test modes shared by the testing page and the test panel.

const speedTestModes = [0, 1, 2, 3, 4];

String speedTestModeName(int value) => switch (value) {
  1 => 'Download',
  2 => 'Upload',
  3 => 'Simple download',
  4 => 'Country',
  _ => 'Download and upload',
};
