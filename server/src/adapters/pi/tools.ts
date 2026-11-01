export const piTools: Record<string, string> = { read: 'Read', bash: 'Bash', edit: 'Edit', write: 'Write', grep: 'Grep', find: 'Glob', ls: 'List' };

// Keep native arguments for diagnostics while supplying the shared fields used
// by approval cards and the execution timeline. No Pi parsing belongs in App.
export function piToolInput(input: Record<string, unknown>) {
  return {
    ...input,
    ...(typeof input.path === 'string' ? { file_path: input.path } : {}),
    ...(typeof input.oldText === 'string' ? { old_string: input.oldText } : {}),
    ...(typeof input.newText === 'string' ? { new_string: input.newText } : {}),
  };
}
