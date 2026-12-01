import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/window_control.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/source_editors.dart';
import '../../../widgets/still_form_action.dart';
import '../controller.dart';
import '../entries.dart';
import '../slots.dart';
import 'channels.dart';
import 'plugin_card.dart';
import 'plugin_detail_card.dart';

/// Separated Local Plugins & Plugin Store workspace built with 1:1 square
/// sticky-note cards that expand width & height into a Large Card on click.
class PluginsWorkspacePage extends StatefulWidget {
  const PluginsWorkspacePage({
    super.key,
    required this.controller,
    required this.slots,
  });
  final PluginsWorkspaceController controller;
  final PluginsWorkspaceSlots slots;
  @override
  State<PluginsWorkspacePage> createState() => _PluginsWorkspacePageState();
}

class _PluginsWorkspacePageState extends State<PluginsWorkspacePage> {
  late final _query = TextEditingController(text: widget.controller.query);

  String _localeTag(BuildContext context) =>
      Localizations.localeOf(context).toLanguageTag();

  String _t(BuildContext context, Map<String, String> labels) {
    final locale = Localizations.localeOf(context);
    final tag = locale.toLanguageTag().toLowerCase();
    return labels[tag] ??
        labels[locale.languageCode.toLowerCase()] ??
        labels['en']!;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.controller.loaded) {
        unawaited(widget.controller.browse());
      }
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final owner = widget.controller;
      final updates = owner.updates;
      final l10n = context.l10n;
      final localeTag = _localeTag(context);
      final isStore = owner.filter == 'store';
      final all = owner.allEntries;
      final localCount = all.where((e) => e.installed).length;
      final storeCount = all.where((e) => e.catalog != null).length;
      final visible = isStore ? owner.storeEntries : owner.localEntries;
      final expandedEntry = owner.expandedId == null
          ? null
          : all.where((e) => e.id == owner.expandedId).firstOrNull;
      if (_query.text != owner.query) _query.text = owner.query;

      final localTabLabel = l10n.pluginTabLocal;
      final storeTabLabel = l10n.pluginTabStore;

      return Stack(
        children: [
          PageFrame(
            pageKey: 'page-plugins',
            title: l10n.navPlugins,
            description: _t(context, const {
              'en': 'Manage installed extensions or browse the Plugin Store. Click any card to expand and configure.',
              'zh': '管理已安装的本地插件或浏览插件商店。点击任意方形卡片即可放大配置。',
              'zh-hant': '管理已安裝的本地外掛或瀏覽外掛商店。點擊任意方形卡片即可放大設定。',
              'ja': 'インストール済みプラグインを管理するか、ストアから追加します。カードをクリックして拡大設定できます。',
              'ko': '설치된 플러그인을 관리하거나 스토어를 탐색합니다. 카드를 클릭해 확대하여 설정하세요.',
              'de': 'Installierte Plugins verwalten oder im Store entdecken. Karte zum Konfigurieren anklicken.',
              'fr': 'Gérez vos extensions locales ou explorez la boutique. Cliquez sur une carte pour la configurer.',
              'es': 'Administra tus complementos locales o explora la tienda. Haz clic en una tarjeta para configurarla.',
              'pt': 'Gerencie plugins instalados ou explore a loja. Clique em um cartão para expandir e configurar.',
              'it': 'Gestisci i plugin installati o esplora lo store. Fai clic su una scheda per configurarla.',
              'ru': 'Управляйте установленными плагинами или откройте магазин. Нажмите на карточку для настройки.',
              'ar': 'أدر الإضافات المثبتة أو تصفح المتجر. انقر على أي بطاقة لتوسيعها وضبطها.',
            }),
            actions: [
              IconButton(
                tooltip: l10n.sourceProxySettings,
                onPressed: owner.busy ? null : _proxy,
                icon: const Icon(Icons.lan_outlined),
              ),
              OutlinedButton.icon(
                key: const ValueKey('install-local-plugin-button'),
                onPressed: owner.busy ? null : _local,
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: Text(l10n.pluginInstallLocal),
              ),
            ],
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StillSegmentedTabs<String>(
                  key: const ValueKey('plugins-workspace-tabs'),
                  value: isStore ? 'store' : 'installed',
                  onChanged: owner.setFilter,
                  tabs: [
                    StillTabItem(
                      value: 'installed',
                      itemKey: const ValueKey('plugins-tab-local'),
                      icon: Icons.inventory_2_outlined,
                      label: localTabLabel,
                      count: localCount,
                    ),
                    StillTabItem(
                      value: 'store',
                      itemKey: const ValueKey('plugins-tab-store'),
                      icon: Icons.storefront_outlined,
                      label: storeTabLabel,
                      count: storeCount,
                    ),
                  ],
                ),
                const SizedBox(height: StillSpace.md),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('plugin-catalog-search'),
                        controller: _query,
                        decoration: InputDecoration(
                          labelText: l10n.pluginSearch,
                          prefixIcon: const Icon(Icons.search, size: 18),
                        ),
                        onChanged: owner.setQuery,
                      ),
                    ),
                    const SizedBox(width: StillSpace.xs),
                    StillFormAction(
                      child: IconButton(
                        key: const ValueKey('plugin-refresh-button'),
                        tooltip: l10n.refresh,
                        onPressed: owner.busy ? null : owner.browse,
                        icon: const Icon(Icons.refresh),
                      ),
                    ),
                  ],
                ),
                if (isStore) ...[
                  const SizedBox(height: StillSpace.xs),
                  PluginChannels(controller: owner),
                ] else
                  const SizedBox(height: StillSpace.md),
                if (updates.busy && owner.installingId == null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: StillSpace.md),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                if (updates.waitingForWifi)
                  Padding(
                    padding: const EdgeInsets.only(bottom: StillSpace.md),
                    child: StillInfoBanner(
                      icon: Icons.wifi_outlined,
                      message: l10n.downloadWaitingForWifi,
                    ),
                  ),
                for (final error in [
                  owner.error,
                  owner.inventoryError,
                ].nonNulls)
                  Padding(
                    padding: const EdgeInsets.only(bottom: StillSpace.md),
                    child: StillInfoBanner(
                      icon: Icons.error_outline,
                      message: error,
                      isError: true,
                    ),
                  ),
                if (visible.isNotEmpty)
                  _StickyNoteGrid(
                    entries: visible,
                    localeTag: localeTag,
                    controller: owner,
                    categoryFor: (entry) => _categoryLabel(context, entry),
                    statusFor: (entry) => _statusLabel(context, entry),
                  )
                else if (owner.loaded && !updates.busy)
                  Column(
                    children: [
                      EmptyPageState(
                        icon: isStore
                            ? Icons.storefront_outlined
                            : Icons.extension_outlined,
                        title: owner.query.isNotEmpty
                            ? l10n.pluginSearchEmpty
                            : isStore
                            ? storeTabLabel
                            : localTabLabel,
                        message: owner.query.isNotEmpty
                            ? _t(context, const {
                                'en': 'Try a different keyword or clear the search filter.',
                                'zh': '尝试更换关键词或清除搜索条件。',
                                'zh-hant': '嘗試更換關鍵字或清除搜尋條件。',
                                'ja': '別のキーワードを試すか検索条件をクリアしてください。',
                                'ko': '다른 검색어를 입력하거나 필터를 지워 보세요.',
                                'de': 'Versuchen Sie ein anderes Stichwort oder leeren Sie die Suche.',
                                'fr': 'Essayez un autre mot-clé ou effacez la recherche.',
                                'es': 'Prueba otra palabra clave o borra el filtro de búsqueda.',
                                'pt': 'Tente outra palavra-chave ou limpe o filtro de busca.',
                                'it': 'Prova un’altra parola chiave o cancella la ricerca.',
                                'ru': 'Попробуйте другой запрос или очистите поиск.',
                                'ar': 'جرّب كلمة مختلفة أو امسح عامل تصفية البحث.',
                              })
                            : isStore
                            ? l10n.pluginCatalogEmpty
                            : _t(context, const {
                                'en': 'No optional plugins installed yet. Browse the Plugin Store to add sources, widgets, or tools.',
                                'zh': '尚未安装可选插件。前往插件商店按需安装壁纸源、小组件或增强工具。',
                                'zh-hant': '尚未安裝可選外掛。前往外掛商店按需安裝桌布來源、小工具或增強工具。',
                                'ja': 'まだプラグインがインストールされていません。ストアから追加できます。',
                                'ko': '설치된 선택 플러그인이 없습니다. 스토어에서 추가할 수 있습니다.',
                                'de': 'Noch keine optionalen Plugins installiert. Öffnen Sie den Store, um Erweiterungen hinzuzufügen.',
                                'fr': 'Aucune extension optionnelle installée. Parcourez la boutique pour en ajouter.',
                                'es': 'Aún no hay complementos opcionales instalados. Explora la tienda para añadirlos.',
                                'pt': 'Nenhum plugin opcional instalado ainda. Explore a loja para adicionar.',
                                'it': 'Nessun plugin opzionale installato. Esplora lo store per aggiungerli.',
                                'ru': 'Дополнительные плагины пока не установлены. Откройте магазин для установки.',
                                'ar': 'لا توجد إضافات اختيارية مثبتة بعد. تصفح المتجر لإضافتها.',
                              }),
                      ),
                      if (owner.query.isNotEmpty)
                        OutlinedButton.icon(
                          key: const ValueKey('empty-clear-plugin-search'),
                          onPressed: () {
                            _query.clear();
                            owner.setQuery('');
                          },
                          icon: const Icon(Icons.close, size: 16),
                          label: Text(l10n.cancel),
                        )
                      else if (!isStore)
                        FilledButton.icon(
                          key: const ValueKey('empty-open-plugin-store'),
                          onPressed: () => owner.setFilter('store'),
                          icon: const Icon(Icons.storefront_outlined),
                          label: Text(storeTabLabel),
                        ),
                    ],
                  ),
                if (isStore && updates.catalogIssues.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: StillSpace.md),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(l10n.pluginCatalogIssues),
                      children: [
                        SelectableText(updates.catalogIssues.join('\n')),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              ignoring: expandedEntry == null,
              child: AnimatedSwitcher(
                duration: StillMotion.duration(context, StillMotion.fast),
                switchInCurve: StillMotion.curve,
                switchOutCurve: StillMotion.curve,
                child: expandedEntry == null
                    ? const SizedBox.shrink(key: ValueKey('no-plugin-modal'))
                    : PluginDetailLargeCard(
                        key: ValueKey('plugin-modal-${expandedEntry.id}'),
                        entry: expandedEntry,
                        controller: owner,
                        slots: widget.slots,
                        localeTag: localeTag,
                        categoryLabel: _categoryLabel(context, expandedEntry),
                        onClose: owner.closeCard,
                      ),
              ),
            ),
          ),
        ],
      );
    },
  );

  String _categoryLabel(BuildContext context, PluginCenterEntry entry) {
    final kind =
        entry.catalog?.kind ??
        (entry.widget != null
            ? 'widget'
            : entry.source != null
            ? 'source'
            : entry.processor != null
            ? 'image_processor'
            : entry.text != null
            ? 'text_processor'
            : entry.policy != null
            ? 'content_policy'
            : 'ui');
    return switch (kind) {
      'source' => _t(context, const {
        'en': 'Source',
        'zh': '壁纸源',
        'zh-hant': '桌布來源',
        'ja': 'ソース',
        'ko': '소스',
        'de': 'Quelle',
        'fr': 'Source',
        'es': 'Fuente',
        'pt': 'Fonte',
        'it': 'Fonte',
        'ru': 'Источник',
        'ar': 'مصدر',
      }),
      'widget' => _t(context, const {
        'en': 'Widget',
        'zh': '小组件',
        'zh-hant': '小工具',
        'ja': 'ウィジェット',
        'ko': '위젯',
        'de': 'Widget',
        'fr': 'Widget',
        'es': 'Widget',
        'pt': 'Widget',
        'it': 'Widget',
        'ru': 'Виджет',
        'ar': 'أداة',
      }),
      'image_processor' => _t(context, const {
        'en': 'Imaging',
        'zh': '图像处理',
        'zh-hant': '影像處理',
        'ja': '画像処理',
        'ko': '이미지',
        'de': 'Bild',
        'fr': 'Image',
        'es': 'Imagen',
        'pt': 'Imagem',
        'it': 'Immagine',
        'ru': 'Графика',
        'ar': 'صور',
      }),
      'text_processor' => _t(context, const {
        'en': 'Translation',
        'zh': '文本翻译',
        'zh-hant': '文字翻譯',
        'ja': '翻訳',
        'ko': '번역',
        'de': 'Text',
        'fr': 'Texte',
        'es': 'Texto',
        'pt': 'Texto',
        'it': 'Testo',
        'ru': 'Текст',
        'ar': 'نص',
      }),
      'content_policy' => _t(context, const {
        'en': 'Feed Mix',
        'zh': '内容策略',
        'zh-hant': '內容策略',
        'ja': 'ポリシー',
        'ko': '정책',
        'de': 'Richtlinie',
        'fr': 'Règle',
        'es': 'Política',
        'pt': 'Política',
        'it': 'Criterio',
        'ru': 'Правило',
        'ar': 'سياسة',
      }),
      _ => _t(context, const {
        'en': 'Extension',
        'zh': '扩展',
        'zh-hant': '擴充',
        'ja': '拡張',
        'ko': '확장',
        'de': 'Erweiterung',
        'fr': 'Module',
        'es': 'Extensión',
        'pt': 'Extensão',
        'it': 'Estensione',
        'ru': 'Модуль',
        'ar': 'ملحق',
      }),
    };
  }

  String _builtinLabel(BuildContext context) => _t(context, const {
    'en': 'Built-in',
    'zh': '内置',
    'zh-hant': '內建',
    'ja': '内蔵',
    'ko': '내장',
    'de': 'Integriert',
    'fr': 'Intégré',
    'es': 'Integrado',
    'pt': 'Integrado',
    'it': 'Integrato',
    'ru': 'Встроенный',
    'ar': 'مدمج',
  });

  String _statusLabel(BuildContext context, PluginCenterEntry entry) =>
      entry.installed
      ? (entry.builtin
            ? _builtinLabel(context)
            : context.l10n.pluginStatusInstalled)
      : context.l10n.pluginStatusAvailable;

  Future<void> _local() async {
    final owner = widget.controller;
    final path = await WindowControl.pickDirectory();
    if (path != null) await owner.installLocal(path);
  }

  Future<void> _proxy() async {
    final owner = widget.controller;
    try {
      final proxy = await owner.getProxy();
      if (!mounted) return;
      final result = await showProxyEditor(context, proxy);
      if (result != null) await owner.saveProxy(result);
    } catch (error) {
      owner.reportError(error);
    }
  }
}

class _StickyNoteGrid extends StatelessWidget {
  const _StickyNoteGrid({
    required this.entries,
    required this.localeTag,
    required this.controller,
    required this.categoryFor,
    required this.statusFor,
  });

  final List<PluginCenterEntry> entries;
  final String localeTag;
  final PluginsWorkspaceController controller;
  final String Function(PluginCenterEntry) categoryFor;
  final String Function(PluginCenterEntry) statusFor;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = StillSpace.md;
        final width = constraints.maxWidth;
        final columns = width >= 960
            ? 4
            : width >= 680
            ? 3
            : width >= 440
            ? 2
            : 1;
        final tileSize = math.max(
          184.0,
          (width - gap * (columns - 1)) / columns,
        );
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final tileHeight = math.max(
          tileSize,
          212.0 * textScale.clamp(1.0, 1.45),
        );
        return BackdropGroup(
          child: Wrap(
            key: const ValueKey('plugin-sticky-grid'),
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final entry in entries)
                SizedBox(
                  key: ValueKey('plugin-center-${entry.id}'),
                  width: tileSize,
                  height: tileHeight,
                  child: PluginCenterCard(
                    id: entry.id,
                    name: entry.localizedName(localeTag),
                    description: entry.localizedDescription(localeTag),
                    version: entry.version,
                    categoryLabel: categoryFor(entry),
                    statusLabel: statusFor(entry),
                    installed: entry.installed,
                    selected: controller.expandedId == entry.id,
                    logo: entry.logo,
                    busy: controller.installingId == entry.id,
                    onOpen: () => controller.openCard(entry.id),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
