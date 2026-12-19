import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { LOCALES, parseCatalog } from './check-l10n.mjs';

const read = (path) => readFileSync(path, 'utf8');
const mobile = 'mobile-app/mobile/';


test('Dayshield is the display name in every shipped locale and the Android launch labels', () => {
  for (const locale of LOCALES) {
    const catalog = parseCatalog(read(`${mobile}lib/l10n/catalog_${locale}.dart`));
    assert.equal(catalog.get('appTitle'), locale === 'ar' ? 'Dayshield' : 'Dayshield', locale);
    for (const [key, value] of catalog) {
      assert.ok(!value.includes('LifeStyle'), `${locale}:${key} still carries the old brand`);
    }
  }
  assert.equal(JSON.parse(read(`${mobile}lib/l10n/app_en.arb`)).appTitle, 'Dayshield');
  assert.match(read(`${mobile}lib/app.dart`), /title: 'Dayshield'/);

  const gradle = read(`${mobile}android/app/build.gradle.kts`);
  assert.match(gradle, /manifestPlaceholders\["appLabel"\] = "Dayshield"/);
  assert.match(gradle, /manifestPlaceholders\["appLabel"\] = "Dayshield Validation"/);
  for (const folder of ['values', 'values-ar', 'values-de', 'values-es', 'values-fr', 'values-tr']) {
    const base = `${mobile}android/app/src/main/res/${folder}/`;
    for (const file of ['strings.xml', 'subscription_reminders.xml', 'widget_strings.xml']) {
      const path = base + file;
      let source;
      try {
        source = read(path);
      } catch (error) {
        if (error.code === 'ENOENT') continue;
        throw error;
      }
      for (const match of source.matchAll(/<string\b[^>]*>([\s\S]*?)<\/string>/g)) {
        assert.ok(!match[1].includes('LifeStyle'), path);
      }
    }
  }
});

test('the supplied Dayshield artwork is vector in auth and the adaptive launcher icon', () => {
  assert.ok(!read(`${mobile}pubspec.yaml`).includes('livora_logo'));
  assert.match(read(`${mobile}lib/features/auth/presentation/auth_screen.dart`), /DayshieldLogo\(size: 72\)/);
  assert.match(read(`${mobile}lib/core/branding/dayshield_logo.dart`), /class DayshieldLogo extends StatelessWidget/);
  assert.match(read(`${mobile}android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml`), /@drawable\/ic_launcher_foreground/);
  assert.match(read(`${mobile}android/app/src/main/res/drawable/ic_launcher_foreground.xml`), /<vector[\s\S]*android:pathData=/);
  const legacy = read(`${mobile}android/app/src/main/res/mipmap-anydpi/ic_launcher.xml`);
  assert.match(legacy, /<layer-list[\s\S]*@drawable\/ic_launcher_foreground/);
  for (const density of ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
    assert.ok(
      !existsSync(`${mobile}android/app/src/main/res/mipmap-${density}/ic_launcher.png`),
      `${density} legacy PNG must be gone`
    );
  }
  assert.match(
    read(`${mobile}android/app/src/main/res/drawable/ic_notification.xml`),
    /<vector[\s\S]*android:pathData=/
  );
  assert.ok(read(`${mobile}lib/data/notification_service.dart`).includes("'@drawable/ic_notification'"));
  assert.match(read(`${mobile}android/app/src/main/AndroidManifest.xml`), /android:icon="@mipmap\/ic_launcher"/);
});

test('the rename preserves package identity, deep links and notification channel IDs', () => {
  const gradle = read(`${mobile}android/app/build.gradle.kts`);
  assert.match(gradle, /namespace = "com\.example\.lifestyle_mobile"/);
  assert.match(gradle, /applicationId = "com\.lifestyle\.app"/);
  assert.match(gradle, /applicationIdSuffix = "\.validation"/);
  assert.match(read(`${mobile}pubspec.yaml`), /name: lifestyle_mobile/);
  assert.match(read(`${mobile}lib/app.dart`), /class LifeStyleApp extends ConsumerStatefulWidget/);
  const notifications = read(`${mobile}lib/data/notification_service.dart`);
  for (const id of ['lifestyle_real_alarm_channel', 'lifestyle_general_channel', 'lifestyle_calendar_reminders_channel']) {
    assert.ok(notifications.includes(`'${id}'`), id);
  }
});
