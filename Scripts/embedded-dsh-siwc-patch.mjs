import { createHash } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const patches = [
  {
    path: 'lib/auth/index.js',
    sha256: '1bb8b956c6b7b79c8fda5141490e3e2b62d09f665a5cb162f75f3bc3842cdf27',
    replacements: [[
      "url.searchParams.set('agent_name_hint', 'DSH ChatGPT SIWC');",
      "url.searchParams.set('agent_name_hint', 'Codex Bridge');"
    ]]
  },
  {
    path: 'lib/index.js',
    sha256: '06749836da37e46e5b895764a9d6897fc89df32c0d4a64ac1ea77f8448313898',
    replacements: [
      ["        this.controller = new Controller(store, id => ctx.sessions.get(SessionId(id))?.header, async (block, signal) => {",
        "        const bridgeSession = globalThis[Symbol.for('codex-bridge.provider-session')];\n" +
        "        this.controller = new Controller(store, id => bridgeSession ? bridgeSession.header(id) : ctx.sessions.get(SessionId(id))?.header, async (block, signal) => {"],
      ["            confirmedResponses: (options, context, observe) => confirmedResponses(ctx.sessions, options, context, observe),",
        "            confirmedResponses: (options, context, observe) => bridgeSession ? bridgeSession.confirmedResponses(options, context) : confirmedResponses(ctx.sessions, options, context, observe),"]
    ]
  },
  {
    path: 'lib/api/controller.js',
    sha256: 'f6193b16f3a7ad5602274450b5eaec0b0f3344125f0a4a329ec9a22ded3cdf2c',
    replacements: [
      ["this.error = 'ChatGPT 连接操作失败，请检查网络后重试。';",
        "this.error = 'ChatGPT 连接操作失败，原因未识别。';"],
      ['await this.browser(attempt.authorizationUrl);',
        `await this.browser(attempt.authorizationUrl).catch(() => {
                    throw new AuthError('browser_open_failed', '无法打开系统浏览器，请检查默认浏览器后重新登录。');
                });`],
      ['await this.store.connect(value);',
        `await this.store.connect(value).catch(() => {
                        throw new AuthError('credential_store_failed', 'ChatGPT 已授权，但无法保存登录凭据，请检查系统凭据存储后重新登录。');
                    });`],
      // The catalog's context_window is a default compaction window; max_context_window is the
      // model capacity. Without an explicit override, report and plan against the capacity.
      [
        '                const effective = override ?? model.defaultContextWindow;\n',
        '                const effective = override ?? model.maxContextWindow ?? model.defaultContextWindow;\n'
      ]
    ]
  },
  {
    path: 'lib/provider/adapter.js',
    sha256: '0f96af9499c14be80a4f1ed67efa2ed72dfd12521810cced6644b4f3877cf062',
    replacements: [[
      '            ...(contextWindow === undefined ? {} : { context: { contextWindow } }),\n',
      '            ...((contextWindow ?? selected.maxContextWindow) === undefined ? {} :\n' +
      '                { context: { contextWindow: contextWindow ?? selected.maxContextWindow } }),\n'
    ]]
  }
];

export async function patchSiwc(packageRoot) {
  const results = await Promise.all(patches.map(async ({ path, sha256, replacements }) => {
    const filename = join(packageRoot, path);
    let source = await readFile(filename, 'utf8');
    if (createHash('sha256').update(source).digest('hex') !== sha256) {
      throw new Error(`ChatGPT SIWC ${path} does not match the pinned runtime`);
    }
    for (const [before, after] of replacements) {
      if (source.split(before).length !== 2) {
        throw new Error(`ChatGPT SIWC patch does not match ${path}`);
      }
      source = source.replace(before, after);
    }
    return { filename, source };
  }));
  for (const { filename, source } of results) await writeFile(filename, source);
}
