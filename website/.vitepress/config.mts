import { defineConfig } from 'vitepress'
import { groupIconMdPlugin, groupIconVitePlugin } from 'vitepress-plugin-group-icons'
import llmstxt from 'vitepress-plugin-llms'
import { treePlugin } from './tree'

const version = '0.4.0'
// Deployed to GitHub Pages at https://runcobo.github.io/slate/
const base = '/slate/'
const site = 'https://runcobo.github.io/slate/'
const repo = 'https://github.com/runcobo/slate'
const summary =
  'Slate runs background jobs for Crystal from tables in your PostgreSQL, MySQL or SQLite database. Jobs commit with your data, and there is no Redis to run.'

export default defineConfig({
  title: 'Slate',
  titleTemplate: ':title | Slate',
  description: summary,
  lang: 'en-US',
  base,
  cleanUrls: true,
  lastUpdated: true,
  sitemap: {
    hostname: site,
  },
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: `${base}logo.svg` }],
    ['link', { rel: 'apple-touch-icon', href: `${base}apple-touch-icon.png` }],
    ['meta', { name: 'theme-color', content: '#2b5fd9' }],
    ['meta', { property: 'og:type', content: 'website' }],
    ['meta', { property: 'og:site_name', content: 'Slate' }],
    ['meta', { property: 'og:image', content: `${site}og-image.png` }],
    ['meta', { property: 'og:image:width', content: '1200' }],
    ['meta', { property: 'og:image:height', content: '630' }],
    ['meta', { name: 'twitter:card', content: 'summary_large_image' }],
    ['meta', { name: 'twitter:image', content: `${site}og-image.png` }],
    [
      'script',
      { type: 'application/ld+json' },
      JSON.stringify({
        '@context': 'https://schema.org',
        '@type': 'SoftwareSourceCode',
        name: 'Slate',
        description: summary,
        url: site,
        codeRepository: repo,
        programmingLanguage: 'Crystal',
        license: 'https://opensource.org/licenses/MIT',
        version,
      }),
    ],
  ],
  // Per-page canonical URL and social preview text, so search engines index
  // the GitHub Pages address rather than any other copy.
  transformHead({ pageData, title, description }) {
    const path = pageData.relativePath.replace(/(^|\/)index\.md$/, '$1').replace(/\.md$/, '')
    const url = site + path
    const pageTitle = pageData.frontmatter.layout === 'home' ? pageData.title : title
    return [
      ['link', { rel: 'canonical', href: url }],
      ['meta', { property: 'og:url', content: url }],
      ['meta', { property: 'og:title', content: pageTitle }],
      ['meta', { property: 'og:description', content: description }],
      ['meta', { name: 'twitter:title', content: pageTitle }],
      ['meta', { name: 'twitter:description', content: description }],
    ]
  },
  markdown: {
    theme: { light: 'github-light', dark: 'github-dark' },
    lineNumbers: false,
    config(md) {
      md.use(groupIconMdPlugin)
      md.use(treePlugin)
    },
  },
  vite: {
    plugins: [
      groupIconVitePlugin({
        customIcon: {
          '.cr': 'vscode-icons:file-type-crystal',
          crystal: 'vscode-icons:file-type-crystal',
          'shard.yml': 'vscode-icons:file-type-yaml-official',
        },
      }),
      llmstxt(),
    ],
  },
  themeConfig: {
    logo: '/logo.svg',
    nav: [
      { text: 'Guide', link: '/guide/introduction', activeMatch: '/guide/' },
      { text: 'Reference', link: '/reference/settings', activeMatch: '/reference/' },
      { text: 'Cheat Sheet', link: '/guide/cheatsheet' },
      { text: 'Runcobo', link: 'https://runcobo.github.io/runcobo/' },
      {
        text: `v${version}`,
        items: [
          { text: 'Releases', link: `${repo}/releases` },
          { text: 'Contributing', link: '/contributing' },
        ],
      },
    ],
    sidebar: [
      {
        text: 'Getting Started',
        items: [
          { text: 'Why Slate?', link: '/guide/introduction' },
          { text: 'Installation', link: '/guide/installation' },
          { text: 'Quick Start', link: '/guide/quick-start' },
          { text: 'Cheat Sheet', link: '/guide/cheatsheet' },
        ],
      },
      {
        text: 'Writing Jobs',
        items: [
          { text: 'Jobs', link: '/guide/jobs' },
          { text: 'Enqueueing', link: '/guide/enqueueing' },
          { text: 'Retries & Failures', link: '/guide/retries' },
          { text: 'Unique Jobs', link: '/guide/unique' },
          { text: 'Batches', link: '/guide/batches' },
          { text: 'Recurring Jobs', link: '/guide/recurring' },
        ],
      },
      {
        text: 'Running Jobs',
        items: [
          { text: 'Workers', link: '/guide/workers' },
          { text: 'Queues & Priorities', link: '/guide/queues' },
          { text: 'Dependencies & Hooks', link: '/guide/dependencies' },
          { text: 'Request Context', link: '/guide/context' },
        ],
      },
      {
        text: 'Operating',
        items: [
          { text: 'Dashboard', link: '/guide/dashboard' },
          { text: 'Command Line', link: '/guide/command-line' },
          { text: 'Production', link: '/guide/production' },
          { text: 'Testing', link: '/guide/testing' },
        ],
      },
      {
        text: 'Reference',
        items: [
          { text: 'Settings', link: '/reference/settings' },
          { text: 'Tables', link: '/reference/tables' },
        ],
      },
      {
        text: 'Help',
        items: [
          { text: 'FAQ', link: '/faq' },
          { text: 'Contributing', link: '/contributing' },
        ],
      },
    ],
    outline: { level: [2, 3], label: 'On this page' },
    editLink: {
      pattern: `${repo}/edit/main/website/:path`,
      text: 'Edit this page on GitHub',
    },
    footer: {
      message: 'Released under the MIT License.',
      copyright: 'Copyright © Shootingfly and Slate contributors',
    },
    search: { provider: 'local' },
    socialLinks: [{ icon: 'github', link: repo }],
  },
})
