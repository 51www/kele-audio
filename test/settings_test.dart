import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/api/key_value_store.dart';
import 'package:kele_audio/core/domain/playback.dart';
import 'package:kele_audio/core/services/player/progress_store.dart';
import 'package:kele_audio/core/services/settings_store.dart';

/// M5 设置持久化单测：仅 Wi-Fi 占位开关、默认音质写入。
void main() {
  test('PlayerPrefs 音质/播放模式：写入后同 key 重启保留', () {
    final kv = MemoryKeyValueStore();
    final prefs = PlayerPrefs(kv);
    prefs.saveQuality(AudioQuality.q64k);
    prefs.saveMode(PlayMode.loopOne);

    final p2 = PlayerPrefs(kv);
    expect(p2.quality, AudioQuality.q64k);
    expect(p2.mode, PlayMode.loopOne);
  });

  test('默认音质 = 匿名可用最高档 132K（无登录后的唯一高档）', () {
    final prefs = PlayerPrefs(MemoryKeyValueStore());
    expect(prefs.quality, AudioQuality.q132k);
    expect(AudioQuality.values.last, AudioQuality.q132k);
  });

  test('AudioQuality wire：只剩 64k / 132k，历史高音质档回落 132K', () {
    expect(AudioQuality.q64k.wire, '64k');
    expect(AudioQuality.q132k.wire, '132k');
    expect(AudioQuality.fromWire('64k'), AudioQuality.q64k);
    expect(AudioQuality.fromWire('132k'), AudioQuality.q132k);
    // 老版本存档里的 192K / Hi-Res 已下线，读回一律 132K
    expect(AudioQuality.fromWire('192k'), AudioQuality.q132k);
    expect(AudioQuality.fromWire('hires'), AudioQuality.q132k);
    expect(AudioQuality.fromWire(null), AudioQuality.q132k);

    final kv = MemoryKeyValueStore();
    PlayerPrefs(kv).saveQuality(AudioQuality.q132k);
    expect(PlayerPrefs(kv).quality, AudioQuality.q132k);
  });

  test('PlayerPrefs.hiresHintShown：一次性流量提示标记，默认未提示', () {
    final kv = MemoryKeyValueStore();
    final prefs = PlayerPrefs(kv);
    expect(prefs.hiresHintShown, isFalse);

    prefs.saveHiresHintShown();
    expect(PlayerPrefs(kv).hiresHintShown, isTrue);
  });

  test('SettingsStore.wifiOnlyDownload：默认开，可关可开并重启保留', () {
    final kv = MemoryKeyValueStore();
    expect(SettingsStore(kv).wifiOnlyDownload, isTrue);

    final store = SettingsStore(kv);
    store.setWifiOnlyDownload(false);
    expect(SettingsStore(kv).wifiOnlyDownload, isFalse);

    store.setWifiOnlyDownload(true);
    expect(SettingsStore(kv).wifiOnlyDownload, isTrue);
  });

  test('SettingsStore 变更触发 notifyListeners（设置页 watch 刷新）', () async {
    final store = SettingsStore(MemoryKeyValueStore());
    var notified = 0;
    store.addListener(() => notified++);

    await store.setWifiOnlyDownload(false);
    await store.setWifiOnlyDownload(true);
    expect(notified, 2);
  });

  test('SettingsStore.featuredVisible：默认显示，关闭后重启保留', () {
    final kv = MemoryKeyValueStore();
    expect(SettingsStore(kv).featuredVisible, isTrue);

    final store = SettingsStore(kv);
    store.setFeaturedVisible(false);
    expect(SettingsStore(kv).featuredVisible, isFalse);

    store.setFeaturedVisible(true);
    expect(SettingsStore(kv).featuredVisible, isTrue);
  });

  test('SettingsStore 分类显隐：默认全显，隐藏后重启保留，可再显示', () {
    final kv = MemoryKeyValueStore();
    final store = SettingsStore(kv);
    expect(store.isCategoryVisible('xiaoshuo'), isTrue);

    store.setCategoryVisible('xiaoshuo', false);
    store.setCategoryVisible('boke', false);
    expect(SettingsStore(kv).isCategoryVisible('xiaoshuo'), isFalse);
    expect(SettingsStore(kv).isCategoryVisible('boke'), isFalse);
    expect(SettingsStore(kv).isCategoryVisible('music'), isTrue);

    store.setCategoryVisible('xiaoshuo', true);
    expect(SettingsStore(kv).isCategoryVisible('xiaoshuo'), isTrue);
    expect(SettingsStore(kv).isCategoryVisible('boke'), isFalse);
  });

  test('「推荐」类固定显示：无法被隐藏', () {
    final kv = MemoryKeyValueStore();
    final store = SettingsStore(kv);

    store.setCategoryVisible(SettingsStore.pinnedCategoryId, false);
    expect(store.isCategoryVisible(SettingsStore.pinnedCategoryId), isTrue);
    expect(store.hiddenCategoryIds, isEmpty);
    expect(SettingsStore(kv).isCategoryVisible(SettingsStore.pinnedCategoryId),
        isTrue);
  });
}
