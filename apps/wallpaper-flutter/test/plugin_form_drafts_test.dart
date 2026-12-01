import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/plugin_form_drafts.dart';

void main() {
  test(
    'only user edits override fresh saved values and plugins are isolated',
    () {
      final drafts = PluginFormDrafts();
      drafts.remember(
        'one',
        baseline: {'model': 'old', 'endpoint': 'old'},
        values: {'model': 'edited', 'endpoint': 'old', 'secret': 'memory only'},
      );
      expect(drafts.restore('one', {'model': 'new', 'endpoint': 'new'}), {
        'model': 'edited',
        'endpoint': 'new',
        'secret': 'memory only',
      });
      expect(drafts.restore('two', {'model': 'different'}), {
        'model': 'different',
      });
      drafts.committed('one', {'model': 'edited'});
      expect(drafts.restore('one', {'model': 'committed'}), {
        'model': 'committed',
        'secret': 'memory only',
      });
      drafts.clear();
      expect(drafts.restore('one', {'model': 'new'}), {'model': 'new'});
    },
  );
}
