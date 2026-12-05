import { optionalWireText, wireList, wireObject, wireText } from '../native-wire.js';

export function acpCapabilities(value: unknown) {
  const response = wireObject(value);
  if (response.protocolVersion !== 1) throw new Error('agent_protocol_unsupported');
  const capabilities = wireObject(response.agentCapabilities ?? {});
  const deleteCapability = wireObject(capabilities.sessionCapabilities ?? {}).delete;
  return {
    loadSession: capabilities.loadSession === true,
    canDelete: deleteCapability === true ||
      (deleteCapability != null && typeof deleteCapability === 'object' && !Array.isArray(deleteCapability)),
  };
}

function acpOptions(value: unknown) {
  return wireList(value ?? []).flatMap(entry => {
    const option = wireObject(entry);
    return option.options == null ? [option] : wireList(option.options).map(item => wireObject(item));
  });
}

export function acpSession(value: unknown) {
  const session = wireObject(value);
  const configs = wireList(session.configOptions ?? []).map(item => wireObject(item));
  const config = configs.find(item => item.category === 'model');
  const modeConfig = configs.find(item => item.category === 'mode');
  const models = wireObject(session.models ?? {});
  const modes = wireObject(session.modes ?? {});
  const options = config?.options == null
    ? wireList(models.availableModels ?? []).map(item => {
      const model = wireObject(item);
      return { value: model.modelId, name: model.name, description: undefined };
    })
    : acpOptions(config.options);
  return {
    sessionId: optionalWireText(session.sessionId),
    currentMode: optionalWireText(modeConfig?.currentValue ?? modes.currentModeId),
    modelConfigId: config ? wireText(config.id) : undefined,
    currentModel: optionalWireText(config?.currentValue ?? models.currentModelId),
    models: options.filter(option => typeof option.value === 'string').map(option => {
      const value = wireText(option.value);
      return { value, displayName: optionalWireText(option.name) ?? value, description: optionalWireText(option.description) ?? '', resolvedModel: value };
    }),
    hasNarratorMode: wireList(modes.availableModes ?? []).some(item => wireObject(item).id === 'xon') ||
      acpOptions(modeConfig?.options).some(option => option.value === 'xon'),
  };
}

export function acpStopReason(value: unknown) {
  return wireText(wireObject(value).stopReason);
}
