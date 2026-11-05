import { optionalWireText, wireList, wireObject, wireText } from '../native-wire.js';

export function codexModels(value: unknown) {
  const page = wireObject(value);
  const models = wireList(page.data ?? []).map(entry => {
    const model = wireObject(entry);
    return {
      model: wireText(model.model),
      displayName: optionalWireText(model.displayName),
      description: optionalWireText(model.description),
      isDefault: model.isDefault === true,
    };
  });
  return { models, nextCursor: optionalWireText(page.nextCursor) };
}

export function codexThread(value: unknown) {
  const response = wireObject(value);
  const thread = wireObject(response.thread);
  const sandbox = wireObject(response.sandbox ?? {});
  // Newer Codex can return a granular approval policy object. Keep it opaque
  // except for the known string policies used to derive the display mode.
  return {
    id: wireText(thread.id),
    model: optionalWireText(response.model),
    approvalPolicy: response.approvalPolicy,
    sandboxType: optionalWireText(sandbox.type),
  };
}
