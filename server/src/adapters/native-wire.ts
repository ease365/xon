/** Primitive checks for untrusted CLI JSON. Provider-specific shapes stay in their adapters. */
export function wireObject(value: unknown, error = 'invalid_cli_output'): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error(error);
  return value as Record<string, unknown>;
}

export function wireList(value: unknown, error = 'invalid_cli_output'): unknown[] {
  if (!Array.isArray(value)) throw new Error(error);
  return value;
}

export function wireText(value: unknown, error = 'invalid_cli_output'): string {
  if (typeof value !== 'string') throw new Error(error);
  return value;
}

export function optionalWireText(value: unknown, error = 'invalid_cli_output'): string | undefined {
  return value == null ? undefined : wireText(value, error);
}
