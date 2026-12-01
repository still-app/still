import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const siteUrl = process.env.STILL_DOCS_SITE_URL || 'https://still.numolen.com';
const basePath = process.env.STILL_DOCS_BASE || '/docs';

export default defineConfig({
  site: siteUrl,
  base: basePath,
  markdown: {
    gfm: true,
  },
  integrations: [
    starlight({
      title: {
        en: 'Still Docs',
        'zh-CN': 'Still 文档',
      },
      description: 'Documentation for Still — cross-platform local-first desktop wallpaper manager for Windows, Linux, and macOS.',
      logo: {
        replacesTitle: true,
        light: './src/assets/still-logo-light.png',
        dark: './src/assets/still-logo-dark.png',
        alt: 'Still',
      },
      favicon: '/favicon.svg',
      defaultLocale: 'root',
      locales: {
        root: {
          label: 'English',
          lang: 'en',
        },
        'zh-cn': {
          label: '简体中文',
          lang: 'zh-CN',
        },
      },
      social: [
        {
          icon: 'github',
          label: 'GitHub',
          href: 'https://github.com/still-app/still',
        },
      ],
      editLink: {
        baseUrl: 'https://github.com/still-app/still/edit/main/apps/docs/',
      },
      customCss: ['./src/styles/custom.css'],
      head: [
        {
          tag: 'meta',
          attrs: {
            name: 'theme-color',
            content: '#1e2328',
          },
        },
      ],
      sidebar: [
        {
          label: 'Getting Started',
          translations: { 'zh-CN': '入门' },
          items: [
            {
              slug: 'getting-started/installation',
              label: 'Installation',
              translations: { 'zh-CN': '安装' },
            },
            {
              slug: 'getting-started/quick-start',
              label: 'Quick Start',
              translations: { 'zh-CN': '快速开始' },
            },
          ],
        },
        {
          label: 'Using Still',
          translations: { 'zh-CN': '使用指南' },
          items: [
            {
              slug: 'guides/library',
              label: 'Library & Detail Panel',
              translations: { 'zh-CN': '图库与详情卡' },
            },
            {
              slug: 'guides/sources',
              label: 'Sources',
              translations: { 'zh-CN': '壁纸来源' },
            },
            {
              slug: 'guides/source-credentials',
              label: 'Source Credentials',
              translations: { 'zh-CN': '来源凭据指南' },
            },
            {
              slug: 'guides/displays-and-fit',
              label: 'Displays & Image Fit',
              translations: { 'zh-CN': '显示器与画面适配' },
            },
            {
              slug: 'guides/automatic-wallpapers',
              label: 'Automatic Wallpapers',
              translations: { 'zh-CN': '自动壁纸' },
            },
            {
              slug: 'guides/super-resolution',
              label: 'Super Resolution',
              translations: { 'zh-CN': '画质增强' },
            },
            {
              slug: 'guides/widgets-and-translation',
              label: 'Widgets & Story Translation',
              translations: { 'zh-CN': '小组件与故事翻译' },
            },
            {
              slug: 'guides/storage-and-backups',
              label: 'Storage & Backups',
              translations: { 'zh-CN': '存储与备份' },
            },
          ],
        },
        {
          label: 'Platforms',
          translations: { 'zh-CN': '平台支持' },
          items: [
            {
              slug: 'platforms/windows',
              label: 'Windows',
              translations: { 'zh-CN': 'Windows' },
            },
            {
              slug: 'platforms/macos',
              label: 'macOS',
              translations: { 'zh-CN': 'macOS' },
            },
            {
              slug: 'platforms/linux',
              label: 'Linux',
              translations: { 'zh-CN': 'Linux' },
            },
          ],
        },
        {
          label: 'Sync & Self-Hosting',
          translations: { 'zh-CN': '同步与自托管' },
          items: [
            {
              slug: 'sync/account-sync',
              label: 'Account Sync',
              translations: { 'zh-CN': '账户同步' },
            },
            {
              slug: 'sync/wallpaper-sync',
              label: 'Cross-Device Wallpaper Sync',
              translations: { 'zh-CN': '跨设备壁纸同步' },
            },
            {
              slug: 'sync/self-hosting',
              label: 'Self-Hosting Still Cloud',
              translations: { 'zh-CN': '自托管 Still Cloud' },
            },
          ],
        },
        {
          label: 'Plugins',
          translations: { 'zh-CN': '插件' },
          items: [
            {
              slug: 'plugins/catalog',
              label: 'Built-In Plugins',
              translations: { 'zh-CN': '官方插件列表' },
            },
            {
              slug: 'plugins/channels-and-security',
              label: 'Channels & Sandbox',
              translations: { 'zh-CN': '更新频道与沙箱' },
            },
          ],
        },
        {
          label: 'Developers',
          translations: { 'zh-CN': '开发者' },
          items: [
            {
              slug: 'developers/architecture',
              label: 'Architecture & Build',
              translations: { 'zh-CN': '架构与构建' },
            },
            {
              slug: 'developers/plugin-development',
              label: 'Plugin Development',
              translations: { 'zh-CN': '插件开发' },
            },
            {
              slug: 'developers/widget-plugins',
              label: 'Widget Plugins (API 1.12 / 1.13)',
              translations: { 'zh-CN': '小组件插件开发' },
            },
            {
              slug: 'developers/platform-drivers',
              label: 'Platform Drivers (API 2)',
              translations: { 'zh-CN': '平台驱动协议' },
            },
          ],
        },
        {
          label: 'Reference',
          translations: { 'zh-CN': '参考' },
          items: [
            {
              slug: 'reference/cli',
              label: 'CLI Reference',
              translations: { 'zh-CN': '命令行参考' },
            },
            {
              slug: 'reference/troubleshooting',
              label: 'Troubleshooting',
              translations: { 'zh-CN': '故障排查' },
            },
            {
              slug: 'reference/translations',
              label: 'Help Translate Still',
              translations: { 'zh-CN': '参与多语言翻译' },
            },
          ],
        },
      ],
    }),
  ],
});
