// Alexa Smart Home skill (payload v3) -> LoRa automation server.
// Env: SERVER_URL. No secrets here: the user's Amazon token is passed to the server, which checks it.
import { randomUUID } from "node:crypto";

const SERVER = process.env.SERVER_URL;
const FAN_ON_LEVEL = 60; // % used for "turn on the fan"

const DEVICES = [
  { id: "light-e29e",   node: "E29E", kind: "light",   name: "Light",   description: "LoRa dimmer light" },
  { id: "fan-e29e",     node: "E29E", kind: "fan",     name: "Fan",     description: "LoRa dimmer fan" },
  { id: "curtain-e26d", node: "E26D", kind: "curtain", name: "Curtain", description: "LoRa curtain" },
];

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, Math.round(v)));
const speedToLevel = (s) => clamp(s, 0, 5) * 20;
const levelToSpeed = (l) => clamp(l / 20, 0, 5);
const asset = (assetId) => ({ "@type": "asset", value: { assetId } });
const props = (name) => ({ supported: [{ name }], retrievable: true, proactivelyReported: false });

function capabilities(kind) {
  const caps = [
    { type: "AlexaInterface", interface: "Alexa", version: "3" },
    { type: "AlexaInterface", interface: "Alexa.EndpointHealth", version: "3", properties: props("connectivity") },
  ];
  const power = { type: "AlexaInterface", interface: "Alexa.PowerController", version: "3", properties: props("powerState") };
  if (kind === "light") {
    caps.push(power, { type: "AlexaInterface", interface: "Alexa.BrightnessController", version: "3", properties: props("brightness") });
  } else if (kind === "fan") {
    caps.push(power, {
      type: "AlexaInterface", interface: "Alexa.RangeController", version: "3", instance: "Fan.Speed",
      properties: props("rangeValue"),
      capabilityResources: { friendlyNames: [asset("Alexa.Setting.FanSpeed")] },
      configuration: {
        supportedRange: { minimumValue: 0, maximumValue: 5, precision: 1 },
        presets: [
          { rangeValue: 1, presetResources: { friendlyNames: [asset("Alexa.Value.Minimum"), asset("Alexa.Value.Low")] } },
          { rangeValue: 5, presetResources: { friendlyNames: [asset("Alexa.Value.Maximum"), asset("Alexa.Value.High")] } },
        ],
      },
    });
  } else {
    caps.push({
      type: "AlexaInterface", interface: "Alexa.RangeController", version: "3", instance: "Curtain.Position",
      properties: props("rangeValue"),
      capabilityResources: { friendlyNames: [asset("Alexa.Setting.Opening")] },
      configuration: { supportedRange: { minimumValue: 0, maximumValue: 100, precision: 1 }, unitOfMeasure: "Alexa.Unit.Percent" },
      semantics: {
        actionMappings: [
          { "@type": "ActionsToDirective", actions: ["Alexa.Actions.Close"], directive: { name: "SetRangeValue", payload: { rangeValue: 0 } } },
          { "@type": "ActionsToDirective", actions: ["Alexa.Actions.Open"],  directive: { name: "SetRangeValue", payload: { rangeValue: 100 } } },
        ],
        stateMappings: [
          { "@type": "StatesToValue", states: ["Alexa.States.Closed"], value: 0 },
          { "@type": "StatesToRange", states: ["Alexa.States.Open"], range: { minimumValue: 1, maximumValue: 100 } },
        ],
      },
    });
  }
  return caps;
}

function header(namespace, name, h) {
  return { namespace, name, payloadVersion: "3", messageId: randomUUID(),
           ...(h.correlationToken && { correlationToken: h.correlationToken }) };
}

function alexaError(type, message) { return Object.assign(new Error(message), { alexaType: type }); }

async function api(token, path, body) {
  let res;
  try {
    res = await fetch(SERVER + path, {
      method: body ? "POST" : "GET",
      headers: { Authorization: `Bearer ${token}`, ...(body && { "Content-Type": "application/json" }) },
      body: body && JSON.stringify(body),
      signal: AbortSignal.timeout(6500),
    });
  } catch (e) {
    throw alexaError("BRIDGE_UNREACHABLE", `Server not reachable: ${e.message}`);
  }
  const data = await res.json().catch(() => ({}));
  if (res.ok) return data;
  const msg = data.error || `HTTP ${res.status}`;
  if (res.status === 401) throw alexaError("INVALID_AUTHORIZATION_CREDENTIAL", msg);
  if (res.status === 503) throw alexaError("BRIDGE_UNREACHABLE", msg);
  if (res.status === 502 || res.status === 504) throw alexaError("ENDPOINT_UNREACHABLE", msg);
  if (res.status === 400) throw alexaError("INVALID_VALUE", msg);
  throw alexaError("INTERNAL_ERROR", msg);
}

async function nodeState(token, dev) {
  const s = await api(token, "/api/v1/state");
  const node = (s.nodes || []).find((n) => n.id === dev.node);
  return node && { ...node, reachable: !!(s.master_online && node.reachable) };
}

function properties(dev, node) {
  const t = new Date().toISOString();
  const p = (namespace, name, value, instance) =>
    ({ namespace, ...(instance && { instance }), name, value, timeOfSample: t, uncertaintyInMilliseconds: 500 });
  const out = [p("Alexa.EndpointHealth", "connectivity", { value: node?.reachable ? "OK" : "UNREACHABLE" })];
  if (!node) return out;
  if (dev.kind === "light") {
    const l = node.dimmer?.level ?? 0;
    out.push(p("Alexa.PowerController", "powerState", l > 0 ? "ON" : "OFF"), p("Alexa.BrightnessController", "brightness", l));
  } else if (dev.kind === "fan") {
    const l = node.fan ?? 0;
    out.push(p("Alexa.PowerController", "powerState", l > 0 ? "ON" : "OFF"), p("Alexa.RangeController", "rangeValue", levelToSpeed(l), "Fan.Speed"));
  } else {
    out.push(p("Alexa.RangeController", "rangeValue", node.curtain?.position ?? 0, "Curtain.Position"));
  }
  return out;
}

async function toCommand(d, dev, token) {
  const name = d.header.name, p = d.payload, node = dev.node;
  if (dev.kind === "light") {
    if (name === "TurnOn") return { action: "dim", node, state: "on" };
    if (name === "TurnOff") return { action: "dim", node, state: "off" };
    if (name === "SetBrightness") return { action: "dim", node, state: "set", level: clamp(p.brightness, 0, 100) };
    if (name === "AdjustBrightness") {
      const now = (await nodeState(token, dev))?.dimmer?.level ?? 0;
      return { action: "dim", node, state: "set", level: clamp(now + p.brightnessDelta, 0, 100) };
    }
  } else if (dev.kind === "fan") {
    if (name === "TurnOn") return { action: "fan", node, level: FAN_ON_LEVEL };
    if (name === "TurnOff") return { action: "fan", node, level: 0 };
    if (name === "SetRangeValue") return { action: "fan", node, level: speedToLevel(p.rangeValue) };
    if (name === "AdjustRangeValue") {
      const now = levelToSpeed((await nodeState(token, dev))?.fan ?? 0);
      return { action: "fan", node, level: speedToLevel(now + p.rangeValueDelta) };
    }
  } else {
    let target;
    if (name === "SetRangeValue") target = clamp(p.rangeValue, 0, 100);
    if (name === "AdjustRangeValue") target = clamp(((await nodeState(token, dev))?.curtain?.position ?? 0) + p.rangeValueDelta, 0, 100);
    if (target === 100) return { action: "curtain", node, state: "open" };
    if (target === 0) return { action: "curtain", node, state: "close" };
    if (target !== undefined) return { action: "curtain", node, state: "goto", level: target };
  }
  throw alexaError("INVALID_DIRECTIVE", `Not supported: ${d.header.namespace}.${name}`);
}

export const handler = async (event) => {
  const d = event.directive;
  const { namespace: ns, name } = d.header;
  console.log("directive", ns, name, d.endpoint?.endpointId ?? "");
  try {
    if (ns === "Alexa.Discovery" && name === "Discover") {
      const endpoints = DEVICES.map((dev) => ({
        endpointId: dev.id, manufacturerName: "Home LoRa", friendlyName: dev.name, description: dev.description,
        displayCategories: [{ light: "LIGHT", fan: "FAN", curtain: "INTERIOR_BLIND" }[dev.kind]],
        capabilities: capabilities(dev.kind),
      }));
      return { event: { header: header("Alexa.Discovery", "Discover.Response", d.header), payload: { endpoints } } };
    }
    if (ns === "Alexa.Authorization" && name === "AcceptGrant") {
      return { event: { header: header("Alexa.Authorization", "AcceptGrant.Response", d.header), payload: {} } };
    }
    const dev = DEVICES.find((x) => x.id === d.endpoint?.endpointId);
    if (!dev) throw alexaError("NO_SUCH_ENDPOINT", "Unknown device.");
    const token = d.endpoint.scope.token;
    if (!(ns === "Alexa" && name === "ReportState")) {
      await api(token, "/api/v1/commands", await toCommand(d, dev, token));
    }
    const replyName = ns === "Alexa" && name === "ReportState" ? "StateReport" : "Response";
    return {
      event: { header: header("Alexa", replyName, d.header), endpoint: { endpointId: dev.id }, payload: {} },
      context: { properties: properties(dev, await nodeState(token, dev)) },
    };
  } catch (e) {
    console.error(e);
    return {
      event: { header: header("Alexa", "ErrorResponse", d.header),
               ...(d.endpoint && { endpoint: { endpointId: d.endpoint.endpointId } }),
               payload: { type: e.alexaType || "INTERNAL_ERROR", message: e.message } },
    };
  }
};
