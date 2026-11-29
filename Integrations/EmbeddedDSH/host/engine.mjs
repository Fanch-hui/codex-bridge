import { existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { initProfile } from '@deepseek-ai/dsh-app-boot';
import { createLaunchEnvironmentSnapshot } from '@deepseek-ai/dsh-launch-environment';
import { runProfile } from '@deepseek-ai/dsh/lib/profile-boot.js';
import { clientRoster } from './client-roster.mjs';
import { WORKBENCH_PROMPT } from './workbench-prompt.mjs';

const hostDirectory = dirname(fileURLToPath(import.meta.url));

export async function startEngine(home, { sharedProviders = false, bridgeSkills = false } = {}) {
  process.env.DSH_HOME = home;
  process.env.DSH_TELEMETRY_DISABLED = '1';
  const profile = join(home, 'profiles', 'bridge');
  initProfile(profile, ['@deepseek-ai/dsh-base']);
  const overlay = join(home, 'bridge-host.patch.json');
  mkdirSync(home, { recursive: true });
  const rows = [
    { id: 'credentials', disabled: true },
    { id: 'system-prompt', config: { includeHarnessIdentity: false, personaPrefix: WORKBENCH_PROMPT } },
    { id: 'web', config: { searchProvider: 'bridge-search', fetchProvider: 'http' } },
    { id: 'web-search-deepseek', disabled: true },
    { id: 'web-deepseek-api', disabled: true },
    { id: 'tool-web', config: { searchMaxQueries: 1, searchMaxResults: 5 } },
    // Shared writers use the observed file version to reject stale edits.
    { id: 'fs-observation-policy', disabled: false },
    { id: 'session-query-sqlite', config: { path: ':memory:', openAt: 'first-search', persistedReadConcurrency: 2 } },
    bridgeSkills
      ? { id: 'skill-filesystem', disabled: true }
      : { id: 'skill-filesystem', config: { agentsHome: join(home, 'agents') } },
    { id: 'tool-subagent-control', config: { interrupt: true } },
    { insert: [
      { id: 'bridge-credentials', name: pathToFileURL(join(hostDirectory, 'credentials.mjs')).href },
      { id: 'bridge-search', name: pathToFileURL(join(hostDirectory, 'workbench-search.mjs')).href },
      ...bridgeSkills
        ? [{ id: 'bridge-skills', name: pathToFileURL(join(hostDirectory, 'bridge-skills.mjs')).href }]
        : [],
      { id: 'workspace', name: '@deepseek-ai/dsh-workspace' },
      { id: 'tool-ask-user', name: '@deepseek-ai/dsh-tool-ask-user', config: { mode: 'timed' } },
      { id: 'session-stats', name: '@deepseek-ai/dsh-session-stats' },
      { id: 'session-turn-outline', name: '@deepseek-ai/dsh-session-turn-outline' },
      { id: 'plugin-inventory', name: '@deepseek-ai/dsh-host-plugin-inventory' },
      { id: 'workspace-changes', name: '@deepseek-ai/dsh-workspace-changes' },
      { id: 'session-skills', name: pathToFileURL(join(hostDirectory, 'skill-catalog.mjs')).href },
      { id: 'settings-controller', name: '@deepseek-ai/dsh-api-settings-controller' },
      { id: 'cordis-host-runner', name: '@deepseek-ai/dsh-cordis-host-runner' },
      { id: 'orchestrator', name: pathToFileURL(join(hostDirectory, '..', 'node_modules', 'dsh-plugin-orchestrator', 'lib', 'index.js')).href },
      ...sharedProviders ? [] : [
        { id: 'chatgpt-siwc', name: pathToFileURL(join(hostDirectory, '..', 'node_modules', 'dsh-plugin-chatgpt-siwc', 'lib', 'index.js')).href },
        { id: 'llm-zcode', name: pathToFileURL(join(hostDirectory, '..', 'node_modules', 'dsh-zcode', 'lib', 'index.js')).href },
        { id: 'workbuddy-manager', name: pathToFileURL(join(hostDirectory, '..', 'node_modules', 'dsh-workbuddy-manager', 'lib', 'index.js')).href }
      ],
      ...clientRoster()
    ] }
  ];
  if (sharedProviders) rows.push(...['llm-pi-ai', 'llm-deepseek', 'llm-deepseek-account', 'deepseek-account'].map(id => ({ id, disabled: true })));
  writeFileSync(overlay, JSON.stringify(rows));
  const pnpm = join(hostDirectory, '..', 'node_modules', 'pnpm', 'bin', 'pnpm.cjs');
  if (!existsSync(pnpm)) throw new Error('Bundled pnpm is unavailable');
  return runProfile({
    profile: 'bridge', patchFiles: [overlay], args: [],
    packageManager: { command: process.execPath, args: [pnpm] },
    environment: createLaunchEnvironmentSnapshot([{ source: 'process', values: process.env }])
  });
}
