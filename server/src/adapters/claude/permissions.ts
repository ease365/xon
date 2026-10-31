import { createHash } from 'node:crypto';
import type { PermissionOption, PermissionRule } from '../../domain/types.js';

export function ruleText(rule: PermissionRule): string { return `${rule.toolName}(${rule.ruleContent})`; }

export function permissionKey(toolName: string, input: Record<string, unknown>): string {
  const sorted = (value: any): any => Array.isArray(value) ? value.map(sorted) : value && typeof value === 'object' ? Object.fromEntries(Object.keys(value).sort().map(key => [key, sorted(value[key])])) : value;
  return JSON.stringify([toolName, sorted(input)]);
}

// Present only bounded allow rules, never mode changes or directory grants.
// Matching remains Claude Code's responsibility, including its deny/ask checks.
export function permissionOptions(toolName: string, input: Record<string, unknown>, suggestions: unknown): PermissionOption[] {
  const choices: PermissionRule[][] = [];
  if (Array.isArray(suggestions)) for (const update of suggestions.slice(0, 10)) {
    if (update?.type !== 'addRules' || update.behavior !== 'allow' || !Array.isArray(update.rules) || !update.rules.length || update.rules.length > 8) continue;
    if (update.rules.some((rule: any) => rule?.toolName !== toolName || typeof rule.ruleContent !== 'string' || !rule.ruleContent.trim() || rule.ruleContent.trim() === '*' || rule.ruleContent.length > 4000 || /[\r\n]/.test(rule.ruleContent))) continue;
    choices.push(update.rules.map((rule: PermissionRule) => ({ toolName: rule.toolName, ruleContent: rule.ruleContent })));
  }
  // Some native edit dialogs provide no suggestions. A literal file rule is
  // narrower than accepting every edit and never adds a directory to the scope.
  const path = input.file_path;
  if (!choices.length && ['Write', 'Edit'].includes(toolName) && typeof path === 'string' && /^\/[\w .\/-]+$/.test(path) && !path.split('/').includes('..') && !/\/(?:\.claude|\.git)(?:\/|$)/.test(path)) {
    choices.push([{ toolName: 'Edit', ruleContent: `/${path}` }]);
  }
  const unique = new Map<string, PermissionOption>();
  for (const rules of choices) {
    const label = rules.map(ruleText).join('\n');
    const id = createHash('sha256').update(label).digest('hex');
    unique.set(id, { id, label, rules });
  }
  return [...unique.values()];
}
