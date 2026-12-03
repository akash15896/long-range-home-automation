//! REST API (v1) and the command checks shared with the browser WebSocket.
//!
//!   GET  /api/v1/me         who am I: email, name, role
//!   GET  /api/v1/state      master online?, LED, every node (same JSON the page gets)
//!   POST /api/v1/commands   run a command; waits for the master's LoRa result (up to 15 s)
//!   PUT  /api/v1/nodes/:id/name   name a node (admin); the name is shown instead of its ID
//!   PUT  /api/v1/nodes/:id/dimmable   mark a dimmer node's light dimmable or not (admin)
//!
//! Commands use the same JSON as the page's WebSocket, e.g.
//!   {"action":"relay","node":"E26D","relay":1,"state":"toggle"}
//!   {"action":"curtain","node":"E26D","state":"goto","level":50}
//! Commands for node "all", and "scan", answer 202 at once: watch /api/v1/state or the WebSocket.

use std::{sync::Arc, sync::atomic::Ordering, time::Duration};

use axum::{
    extract::{Path, State},
    http::{header, StatusCode},
    response::{IntoResponse, Response},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};
use tokio::sync::oneshot;

use crate::{
    auth::{user_json, ApiError, AuthUser},
    config::Role,
    broadcast_state, snapshot, AppState,
};

const RESULT_TIMEOUT: Duration = Duration::from_secs(15);
pub const MAX_NODE_NAME: usize = 40;
/// A light that is not dimmable switches on for levels from this one up, and off below it.
pub const SWITCH_ON_LEVEL: u8 = 40;

#[derive(Deserialize, Debug, Default)]
pub struct Command {
    pub action: String,
    pub node: Option<String>,
    pub relay: Option<u8>,
    pub state: Option<String>,
    pub level: Option<u8>,
    /// Set by the server, never by callers: the dimmer switches at once instead of fading.
    #[serde(skip)]
    pub instant: bool,
}

// "all", or a node ID of 1-4 hex digits.
fn valid_node(node: Option<&str>) -> Result<String, String> {
    let node = node.ok_or("Choose a node.")?.to_uppercase();
    let is_id = (1..=4).contains(&node.len()) && node.chars().all(|c| c.is_ascii_hexdigit());
    if node == "ALL" {
        Ok("all".into())
    } else if is_id {
        Ok(node)
    } else {
        Err(format!("Unknown node \"{node}\"."))
    }
}

/// A node name: trimmed, at most 40 characters, no control characters. Empty means "no name".
fn valid_name(name: Option<&str>) -> Result<Option<String>, String> {
    let name = name.unwrap_or_default().trim();
    if name.is_empty() {
        Ok(None)
    } else if name.chars().count() > MAX_NODE_NAME {
        Err(format!("A name can have at most {MAX_NODE_NAME} characters."))
    } else if name.chars().any(char::is_control) {
        Err("A name cannot contain control characters.".into())
    } else {
        Ok(Some(name.to_string()))
    }
}

fn valid_state(state: Option<&str>, allowed: &[&str]) -> Result<String, String> {
    let state = state.unwrap_or_default();
    if allowed.contains(&state) { Ok(state.to_string()) } else { Err(format!("Unknown state \"{state}\".")) }
}

/// The role a command needs. Setup and diagnostics are admin-only.
pub fn required_role(cmd: &Command) -> Role {
    let state = cmd.state.as_deref();
    match cmd.action.as_str() {
        "led" | "scan" => Role::Admin,
        "curtain" if state == Some("learn") => Role::Admin,
        "fan" if state == Some("home") => Role::Admin,
        _ => Role::Member,
    }
}

/// Checks a command and turns it into the message the ESP32 master understands.
pub fn build(cmd: &Command, id: u64) -> Result<Value, String> {
    let out = match cmd.action.as_str() {
        "led" => {
            let state = valid_state(cmd.state.as_deref(), &["on", "off"])?;
            json!({ "type": "command", "id": id, "action": "led", "state": state })
        }
        "relay" => {
            let node = valid_node(cmd.node.as_deref())?;
            let relay = cmd.relay.filter(|r| *r <= 4).ok_or("Relay must be 1-4, or 0 for all.")?;
            let state = valid_state(cmd.state.as_deref(), &["on", "off", "toggle"])?;
            json!({ "type": "command", "id": id, "action": "relay", "node": node, "relay": relay, "state": state })
        }
        "fan" => {
            let node = valid_node(cmd.node.as_deref())?;
            if node == "all" {
                return Err("Choose one node for the fan.".into());
            }
            if cmd.state.as_deref() == Some("home") {
                json!({ "type": "command", "id": id, "action": "fan", "node": node, "state": "home" })
            } else {
                let level = cmd.level.filter(|l| *l <= 100).ok_or("Fan level must be 0-100.")?;
                json!({ "type": "command", "id": id, "action": "fan", "node": node, "state": "set", "level": level })
            }
        }
        "curtain" => {
            let node = valid_node(cmd.node.as_deref())?;
            let state = valid_state(cmd.state.as_deref(), &["open", "close", "stop", "learn", "goto"])?;
            if state == "goto" {
                let level = cmd.level.filter(|l| *l <= 100).ok_or("Curtain position must be 0-100.")?;
                json!({ "type": "command", "id": id, "action": "curtain", "node": node, "state": state, "level": level })
            } else {
                json!({ "type": "command", "id": id, "action": "curtain", "node": node, "state": state })
            }
        }
        "dim" => {
            let node = valid_node(cmd.node.as_deref())?;
            let state = valid_state(cmd.state.as_deref(), &["set", "next", "on", "off"])?;
            if state == "set" {
                let level = cmd.level.filter(|l| *l <= 100).ok_or("Dimmer level must be 0-100.")?;
                let mut out = json!({ "type": "command", "id": id, "action": "dim", "node": node, "state": state, "level": level });
                if cmd.instant {
                    out["instant"] = json!(true);
                }
                out
            } else {
                json!({ "type": "command", "id": id, "action": "dim", "node": node, "state": state })
            }
        }
        "status" => {
            let node = valid_node(cmd.node.as_deref())?;
            json!({ "type": "command", "id": id, "action": "status", "node": node })
        }
        "scan" => json!({ "type": "command", "id": id, "action": "scan" }),
        other => return Err(format!("Unknown action \"{other}\".")),
    };
    Ok(out)
}

/// A light that is not dimmable only switches fully on or off, at once (no fade). Levels from
/// SWITCH_ON_LEVEL up mean on, lower ones off, and "next" toggles. Anything else is passed on
/// unchanged for `build` to refuse.
pub fn on_off_only(cmd: &Command, now_on: bool) -> Command {
    let on = match (cmd.state.as_deref(), cmd.level) {
        (Some("on"), _) => true,
        (Some("off"), _) => false,
        (Some("next"), _) => !now_on,
        (Some("set"), Some(level)) if level <= 100 => level >= SWITCH_ON_LEVEL,
        _ => {
            return Command { action: cmd.action.clone(), node: cmd.node.clone(), state: cmd.state.clone(), level: cmd.level, ..Default::default() };
        }
    };
    Command {
        action: "dim".into(),
        node: cmd.node.clone(),
        state: Some("set".into()),
        level: Some(if on { 100 } else { 0 }),
        relay: None,
        instant: true,
    }
}

/// The on/off-only version of a "dim" command for one node whose light is not dimmable.
/// None for every other command (also for node "all", which keeps fading).
async fn for_non_dimmable(st: &AppState, cmd: &Command) -> Option<Command> {
    if cmd.action != "dim" {
        return None;
    }
    let node = valid_node(cmd.node.as_deref()).ok()?;
    let status = st.status.lock().await;
    if !status.not_dimmable.contains(&node) {
        return None;
    }
    let now_on = status.nodes.get(&node).and_then(|n| n.dimmer.as_ref()).and_then(|d| d["level"].as_u64()).is_some_and(|l| l > 0);
    Some(on_off_only(cmd, now_on))
}

/// Problems with a command, as the HTTP status they map to.
pub enum CommandError {
    Forbidden(String),
    Invalid(String),
    Offline,
}

impl CommandError {
    pub fn message(&self) -> String {
        match self {
            CommandError::Forbidden(m) | CommandError::Invalid(m) => m.clone(),
            CommandError::Offline => "The ESP32 master is offline, so the command was not sent.".into(),
        }
    }
}

impl From<CommandError> for ApiError {
    fn from(e: CommandError) -> Self {
        let status = match e {
            CommandError::Forbidden(_) => StatusCode::FORBIDDEN,
            CommandError::Invalid(_) => StatusCode::BAD_REQUEST,
            CommandError::Offline => StatusCode::SERVICE_UNAVAILABLE,
        };
        ApiError(status, e.message())
    }
}

/// Checks permission and the command, then sends it to the master. Returns the command id and
/// the receiver for its result when `wait` is set.
pub async fn dispatch(
    st: &AppState,
    who: &str,
    role: Role,
    cmd: &Command,
    wait: bool,
) -> Result<(u64, Option<oneshot::Receiver<Value>>), CommandError> {
    if required_role(cmd) == Role::Admin && role != Role::Admin {
        return Err(CommandError::Forbidden(format!("Only an admin can run \"{}\" commands like this one.", cmd.action)));
    }
    let switched = for_non_dimmable(st, cmd).await;
    let cmd = switched.as_ref().unwrap_or(cmd);
    let id = st.next_id.fetch_add(1, Ordering::Relaxed);
    let out = build(cmd, id).map_err(CommandError::Invalid)?;

    let rx = if wait {
        let (tx, rx) = oneshot::channel();
        st.waiters.lock().await.insert(id, tx);
        Some(rx)
    } else {
        None
    };
    let sent = {
        let device = st.device.lock().await;
        device.as_ref().is_some_and(|(_, tx)| tx.send(out.to_string()).is_ok())
    };
    if !sent {
        st.waiters.lock().await.remove(&id);
        return Err(CommandError::Offline);
    }
    println!("command {id} from {who}: {out}");
    Ok((id, rx))
}

// ---------- handlers ----------

pub async fn me(user: AuthUser) -> Json<Value> {
    Json(user_json(&user.user, user.role))
}

pub async fn state(State(st): State<Arc<AppState>>, _user: AuthUser) -> Response {
    let snap = snapshot(&*st.status.lock().await);
    ([(header::CONTENT_TYPE, "application/json")], snap).into_response()
}

pub async fn command(State(st): State<Arc<AppState>>, user: AuthUser, Json(cmd): Json<Command>) -> Result<Response, ApiError> {
    let fan_out = cmd.action == "scan" || cmd.node.as_deref().is_some_and(|n| n.eq_ignore_ascii_case("all"));
    let (id, rx) = dispatch(&st, &user.user.email, user.role, &cmd, !fan_out).await?;
    let Some(rx) = rx else {
        return Ok((StatusCode::ACCEPTED, Json(json!({ "id": id, "status": "sent" }))).into_response());
    };
    match tokio::time::timeout(RESULT_TIMEOUT, rx).await {
        Ok(Ok(result)) => {
            let status = if result["ok"] == true { StatusCode::OK } else { StatusCode::BAD_GATEWAY };
            Ok((status, Json(json!({ "id": id, "result": result }))).into_response())
        }
        _ => {
            st.waiters.lock().await.remove(&id);
            Ok((StatusCode::GATEWAY_TIMEOUT, Json(json!({ "id": id, "error": "No answer from the master in time." }))).into_response())
        }
    }
}

#[derive(Deserialize, Debug, Default)]
pub struct NodeName {
    pub name: Option<String>,
}

/// Names a node, or removes its name (empty or null). Admin only, like the other setup actions.
pub async fn rename_node(
    State(st): State<Arc<AppState>>,
    user: AuthUser,
    Path(id): Path<String>,
    Json(body): Json<NodeName>,
) -> Result<Json<Value>, ApiError> {
    if user.role != Role::Admin {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "Only an admin can rename nodes."));
    }
    let node = valid_node(Some(id.as_str())).map_err(|e| ApiError::new(StatusCode::BAD_REQUEST, e))?;
    if node == "all" {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "Choose one node."));
    }
    let name = valid_name(body.name.as_deref()).map_err(|e| ApiError::new(StatusCode::BAD_REQUEST, e))?;
    if let Err(e) = st.db.set_node_name(&node, name.as_deref(), &user.user.email) {
        eprintln!("could not save the name of node {node}: {e}");
        return Err(ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "Could not save the name."));
    }
    println!("node {node} renamed by {}: {name:?}", user.user.email);
    let text = {
        let mut status = st.status.lock().await;
        match &name {
            Some(n) => {
                status.names.insert(node.clone(), n.clone());
                format!("Node {node} is now called \"{n}\".")
            }
            None => {
                status.names.remove(&node);
                format!("Node {node} has no name now.")
            }
        }
    };
    broadcast_state(&st, Some((text, "info"))).await;
    Ok(Json(json!({ "id": node, "name": name })))
}

#[derive(Deserialize, Debug, Default)]
pub struct Dimmable {
    pub dimmable: Option<bool>,
}

/// Marks a dimmer node's light as dimmable (fades, any level) or not (switches on/off at once).
/// Admin only, like naming.
pub async fn set_dimmable(
    State(st): State<Arc<AppState>>,
    user: AuthUser,
    Path(id): Path<String>,
    Json(body): Json<Dimmable>,
) -> Result<Json<Value>, ApiError> {
    if user.role != Role::Admin {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "Only an admin can change whether a light is dimmable."));
    }
    let node = valid_node(Some(id.as_str())).map_err(|e| ApiError::new(StatusCode::BAD_REQUEST, e))?;
    if node == "all" {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "Choose one node."));
    }
    let dimmable = body.dimmable.ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "Send \"dimmable\": true or false."))?;
    if let Err(e) = st.db.set_dimmable(&node, dimmable, &user.user.email) {
        eprintln!("could not save the dimmable setting of node {node}: {e}");
        return Err(ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "Could not save the setting."));
    }
    println!("node {node} dimmable = {dimmable}, set by {}", user.user.email);
    let text = {
        let mut status = st.status.lock().await;
        let label = crate::node_label(&status, &node);
        if dimmable {
            status.not_dimmable.remove(&node);
            format!("{label}: the light is dimmable and fades.")
        } else {
            status.not_dimmable.insert(node.clone());
            format!("{label}: the light is not dimmable; it switches on and off at once.")
        }
    };
    broadcast_state(&st, Some((text, "info"))).await;
    Ok(Json(json!({ "id": node, "dimmable": dimmable })))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cmd(action: &str, node: Option<&str>, state: Option<&str>, level: Option<u8>) -> Command {
        Command { action: action.into(), node: node.map(Into::into), state: state.map(Into::into), level, ..Default::default() }
    }

    #[test]
    fn setup_commands_are_admin_only() {
        assert_eq!(required_role(&cmd("scan", None, None, None)), Role::Admin);
        assert_eq!(required_role(&cmd("led", None, Some("on"), None)), Role::Admin);
        assert_eq!(required_role(&cmd("curtain", Some("E26D"), Some("learn"), None)), Role::Admin);
        assert_eq!(required_role(&cmd("fan", Some("E26D"), Some("home"), None)), Role::Admin);
        assert_eq!(required_role(&cmd("curtain", Some("E26D"), Some("goto"), Some(50))), Role::Member);
        assert_eq!(required_role(&cmd("dim", Some("E29E"), Some("next"), None)), Role::Member);
    }

    fn test_state() -> AppState {
        crate::new_state(crate::config::test_config(), crate::db::Db::open(":memory:").unwrap(), reqwest::Client::new())
    }

    #[tokio::test]
    async fn members_cannot_run_setup_commands() {
        let st = test_state();
        let scan = cmd("scan", None, None, None);
        assert!(matches!(dispatch(&st, "kid", Role::Member, &scan, false).await, Err(CommandError::Forbidden(_))));
        let learn = cmd("curtain", Some("E26D"), Some("learn"), None);
        assert!(matches!(dispatch(&st, "kid", Role::Member, &learn, false).await, Err(CommandError::Forbidden(_))));
        // Allowed for a member, but no master is connected in this test.
        let open = cmd("curtain", Some("E26D"), Some("open"), None);
        assert!(matches!(dispatch(&st, "kid", Role::Member, &open, true).await, Err(CommandError::Offline)));
        assert!(st.waiters.lock().await.is_empty(), "a refused command must not leave a waiter behind");
        assert!(matches!(dispatch(&st, "boss", Role::Admin, &scan, false).await, Err(CommandError::Offline)));
    }

    #[test]
    fn commands_are_validated() {
        let ok = build(&cmd("curtain", Some("e26d"), Some("goto"), Some(40)), 7).unwrap();
        assert_eq!(ok["node"], "E26D");
        assert_eq!(ok["level"], 40);
        assert_eq!(ok["id"], 7);
        assert!(build(&cmd("curtain", Some("E26D"), Some("goto"), Some(101)), 1).is_err());
        assert!(build(&cmd("curtain", Some("E26D"), Some("explode"), None), 1).is_err());
        assert!(build(&cmd("relay", Some("XYZ!"), Some("on"), None), 1).is_err());
        assert!(build(&cmd("fan", Some("all"), None, Some(10)), 1).is_err());
        assert!(build(&cmd("reboot", None, None, None), 1).is_err());
    }

    #[test]
    fn node_names_are_validated() {
        assert_eq!(valid_name(Some("  Living room ")), Ok(Some("Living room".into())));
        assert_eq!(valid_name(Some("   ")), Ok(None));
        assert_eq!(valid_name(None), Ok(None));
        // Characters, not bytes: 40 Devanagari letters are 120 bytes.
        assert!(valid_name(Some("क".repeat(MAX_NODE_NAME).as_str())).unwrap().is_some());
        assert!(valid_name(Some("a".repeat(MAX_NODE_NAME + 1).as_str())).is_err());
        assert!(valid_name(Some("Hall\nway")).is_err());
    }

    fn caller(role: Role) -> AuthUser {
        let user = crate::db::User { id: 1, email: "someone@example.com".into(), name: None };
        AuthUser { user, role, family: "f".into(), via: crate::auth::Via::Bearer }
    }

    async fn rename(st: &Arc<AppState>, role: Role, id: &str, name: Option<&str>) -> Result<Value, StatusCode> {
        let body = NodeName { name: name.map(Into::into) };
        rename_node(State(st.clone()), caller(role), Path(id.into()), Json(body)).await.map(|j| j.0).map_err(|e| e.0)
    }

    #[tokio::test]
    async fn admins_name_nodes_and_the_state_shows_it() {
        let st = Arc::new(test_state());
        st.status.lock().await.nodes.insert("E26D".into(), Default::default());

        assert_eq!(rename(&st, Role::Member, "E26D", Some("Curtain")).await, Err(StatusCode::FORBIDDEN));
        assert_eq!(rename(&st, Role::Admin, "all", Some("Everything")).await, Err(StatusCode::BAD_REQUEST));
        assert_eq!(rename(&st, Role::Admin, "E26D", Some("x".repeat(41).as_str())).await, Err(StatusCode::BAD_REQUEST));

        let ok = rename(&st, Role::Admin, "e26d", Some(" Living room curtain ")).await.unwrap();
        assert_eq!(ok, json!({ "id": "E26D", "name": "Living room curtain" }));
        let snap: Value = serde_json::from_str(&snapshot(&*st.status.lock().await)).unwrap();
        assert_eq!(snap["nodes"][0]["name"], "Living room curtain");
        assert_eq!(st.db.node_names().unwrap()["E26D"], "Living room curtain");

        // A node that is not in the list right now can be named too; an empty name removes it.
        rename(&st, Role::Admin, "77CA", Some("Garage")).await.unwrap();
        rename(&st, Role::Admin, "E26D", Some("")).await.unwrap();
        let snap: Value = serde_json::from_str(&snapshot(&*st.status.lock().await)).unwrap();
        assert_eq!(snap["nodes"][0]["name"], Value::Null);
        assert_eq!(st.db.node_names().unwrap().into_keys().collect::<Vec<_>>(), ["77CA"]);
    }

    #[test]
    fn non_dimmable_lights_only_switch_on_or_off_at_once() {
        let dim = |state: &str, level: Option<u8>| cmd("dim", Some("E29E"), Some(state), level);
        let parts = |c: Command| (c.state.unwrap(), c.level, c.instant);
        let set = |level: u8| ("set".to_string(), Some(level), true);
        assert_eq!(parts(on_off_only(&dim("on", None), false)), set(100));
        assert_eq!(parts(on_off_only(&dim("off", None), true)), set(0));
        assert_eq!(parts(on_off_only(&dim("set", Some(40)), false)), set(100));
        assert_eq!(parts(on_off_only(&dim("set", Some(39)), true)), set(0));
        assert_eq!(parts(on_off_only(&dim("next", None), false)), set(100));
        assert_eq!(parts(on_off_only(&dim("next", None), true)), set(0));
        // Bad commands are not turned into good ones.
        assert!(build(&on_off_only(&dim("set", Some(101)), false), 1).is_err());
        assert!(build(&on_off_only(&dim("blink", None), false), 1).is_err());

        let out = build(&on_off_only(&dim("on", None), false), 3).unwrap();
        assert_eq!(out["instant"], true);
        assert_eq!(out["level"], 100);
        // A dimmable light fades as before: no "instant" in the message.
        assert_eq!(build(&dim("set", Some(50)), 4).unwrap().get("instant"), None);
    }

    async fn mark(st: &Arc<AppState>, role: Role, id: &str, dimmable: Option<bool>) -> Result<Value, StatusCode> {
        set_dimmable(State(st.clone()), caller(role), Path(id.into()), Json(Dimmable { dimmable })).await.map(|j| j.0).map_err(|e| e.0)
    }

    #[tokio::test]
    async fn admins_mark_lights_not_dimmable() {
        let st = Arc::new(test_state());
        st.status.lock().await.nodes.insert("E29E".into(), Default::default());

        assert_eq!(mark(&st, Role::Member, "E29E", Some(false)).await, Err(StatusCode::FORBIDDEN));
        assert_eq!(mark(&st, Role::Admin, "all", Some(false)).await, Err(StatusCode::BAD_REQUEST));
        assert_eq!(mark(&st, Role::Admin, "E29E", None).await, Err(StatusCode::BAD_REQUEST));
        let snap: Value = serde_json::from_str(&snapshot(&*st.status.lock().await)).unwrap();
        assert_eq!(snap["nodes"][0]["dimmable"], true);

        assert_eq!(mark(&st, Role::Admin, "e29e", Some(false)).await.unwrap(), json!({ "id": "E29E", "dimmable": false }));
        let snap: Value = serde_json::from_str(&snapshot(&*st.status.lock().await)).unwrap();
        assert_eq!(snap["nodes"][0]["dimmable"], false);
        assert!(st.db.not_dimmable().unwrap().contains("E29E"));

        let switched = for_non_dimmable(&st, &cmd("dim", Some("e29e"), Some("set"), Some(70))).await.unwrap();
        assert_eq!((switched.level, switched.instant), (Some(100), true));
        assert!(for_non_dimmable(&st, &cmd("dim", Some("all"), Some("on"), None)).await.is_none());
        assert!(for_non_dimmable(&st, &cmd("fan", Some("E29E"), None, Some(50))).await.is_none());

        mark(&st, Role::Admin, "E29E", Some(true)).await.unwrap();
        assert!(for_non_dimmable(&st, &cmd("dim", Some("E29E"), Some("on"), None)).await.is_none());
    }
}
