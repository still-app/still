import 'dart:ui' show Color;

import 'package:still_desktop/models/wallpaper_asset.dart';

const demoWallpapers = <WallpaperAsset>[
  WallpaperAsset(
    id: 'iceland',
    title: '风蚀海岸',
    assetPath: 'test/fixtures/images/iceland-coast.png',
    sourceUri: 'file:///test/fixtures/images/iceland-coast.png',
    source: WallpaperSource.local,
    sourceDetail: '北境收藏',
    width: 2560,
    height: 1440,
    fileSize: '18.6 MB',
    author: 'Still 生成影像',
    license: '个人收藏，可用于桌面',
    tileAspectRatio: 1.45,
    favorite: true,
    palette: [
      Color(0xFF191918),
      Color(0xFF4B4D49),
      Color(0xFFA8A69F),
      Color(0xFFDDD8CF),
    ],
  ),
  WallpaperAsset(
    id: 'alpine',
    title: '静水山脊',
    assetPath: 'test/fixtures/images/alpine-stillness.png',
    sourceUri: 'https://unsplash.com/s/photos/alpine-lake',
    source: WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
    sourcePluginId: 'org.wallpaper.source.unsplash',
    sourceDetail: '保存的原图',
    width: 2560,
    height: 1440,
    fileSize: '14.2 MB',
    author: 'North Frame',
    license: 'Unsplash License',
    tileAspectRatio: 0.92,
    palette: [
      Color(0xFF1D242A),
      Color(0xFF53606A),
      Color(0xFF9AA4AA),
      Color(0xFFD5D9D9),
    ],
  ),
  WallpaperAsset(
    id: 'concrete',
    title: '冬日构造',
    assetPath: 'test/fixtures/images/concrete-winter.png',
    sourceUri: 'https://www.artstation.com/search?q=brutalist%20winter&sort_by=relevance',
    source: WallpaperSource('org.wallpaper.source.artstation', 'ArtStation'),
    sourcePluginId: 'org.wallpaper.source.artstation',
    sourceDetail: 'Architecture',
    width: 2560,
    height: 1440,
    fileSize: '16.8 MB',
    author: 'Atelier Still',
    license: '作者授权预览',
    tileAspectRatio: 1.12,
    favorite: true,
    palette: [
      Color(0xFF0A0908),
      Color(0xFF34312E),
      Color(0xFF77716B),
      Color(0xFFB8B4AF),
    ],
  ),
  WallpaperAsset(
    id: 'salt',
    title: '盐原脉流',
    assetPath: 'test/fixtures/images/salt-river.png',
    sourceUri: 'https://earthview.withgoogle.com/',
    source: WallpaperSource(
      'org.wallpaper.source.google-earth-view',
      'Google Earth View',
    ),
    sourcePluginId: 'org.wallpaper.source.google-earth-view',
    sourceDetail: '收藏',
    width: 2560,
    height: 1440,
    fileSize: '20.1 MB',
    author: 'Google Earth View',
    license: '来源署名保留',
    tileAspectRatio: 1.72,
    palette: [
      Color(0xFF272523),
      Color(0xFF77726C),
      Color(0xFFB6B0AA),
      Color(0xFFE6E2DF),
    ],
  ),
];

const _demoTileRatios = <double>[
  0.78,
  1.08,
  1.42,
  0.92,
  1.68,
  1.18,
  0.84,
  1.52,
  1.02,
  1.76,
  1.26,
  0.88,
];

final demoGalleryWallpapers = <WallpaperAsset>[
  ...demoWallpapers,
  for (var batch = 1; batch <= 5; batch++)
    for (var index = 0; index < demoWallpapers.length; index++)
      _demoWallpaperVariant(demoWallpapers[index], batch, index),
];

WallpaperAsset _demoWallpaperVariant(
  WallpaperAsset asset,
  int batch,
  int index,
) {
  return WallpaperAsset(
    id: '${asset.id}-scroll-$batch',
    title: '${asset.title} ${batch + 1}',
    assetPath: asset.assetPath,
    sourceUri: asset.sourceUri,
    source: asset.source,
    sourcePluginId: asset.sourcePluginId,
    sourceDetail: '${asset.sourceDetail} · 滚动样本 ${batch + 1}',
    width: asset.width,
    height: asset.height,
    fileSize: asset.fileSize,
    author: asset.author,
    license: asset.license,
    palette: asset.palette,
    tileAspectRatio:
        _demoTileRatios[((batch - 1) * demoWallpapers.length + index) %
            _demoTileRatios.length],
  );
}
