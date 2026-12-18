import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const shell = readFileSync(
  'mobile-app/mobile/lib/features/home/presentation/home_shell.dart',
  'utf8',
);
const focus = readFileSync(
  'mobile-app/mobile/lib/features/focus/presentation/focus_home_screen.dart',
  'utf8',
);
const detox = readFileSync(
  'mobile-app/mobile/lib/features/digital_detox/detox_screen.dart',
  'utf8',
);
const tasksProvider = readFileSync(
  'mobile-app/mobile/lib/features/tasks/state/tasks_provider.dart',
  'utf8',
);
const tasksScreen = readFileSync(
  'mobile-app/mobile/lib/features/tasks/presentation/tasks_screen.dart',
  'utf8',
);

test('home shell builds tabs lazily and does not watch all shield state', () => {
  assert.match(shell, /_visitedTabs/);
  assert.match(shell, /RepaintBoundary\(child: screens\[i\]\)/);
  assert.doesNotMatch(shell, /ref\.watch\(focusShieldProvider\)/);
});

test('focus tab watches narrow slices and builds sections lazily', () => {
  assert.match(focus, /focusShieldProvider\.select/);
  assert.match(focus, /detoxProvider\.select/);
  assert.match(focus, /ListView\.builder/);
  assert.doesNotMatch(focus, /ref\.watch\(focusShieldProvider\)\.asData/);
  assert.doesNotMatch(focus, /ref\.watch\(detoxProvider\)/);
});

test('detox countdown rebuild is isolated from the long panel', () => {
  assert.match(detox, /class _DetoxCountdown extends ConsumerWidget/);
  assert.match(detox, /sessionView/);
  assert.doesNotMatch(detox, /final controller = ref\.watch\(detoxProvider\)/);
});

test('task completion is optimistic and does not refetch the whole list', () => {
  assert.match(tasksProvider, /class TasksNotifier/);
  assert.match(tasksProvider, /void replaceTask\(Task updated\)/);
  assert.match(tasksScreen, /_optimisticDone = done/);
  assert.match(tasksScreen, /replaceTask\(updated\)/);
  const tile = tasksScreen.split('class _TaskTileState')[1].split('class _TaskLoadError')[0];
  assert.doesNotMatch(tile, /CircularProgressIndicator/);
  assert.equal((tile.match(/ref\.invalidate\(tasksProvider\)/g) ?? []).length, 1);
});
