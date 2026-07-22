use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        Path, Query, State,
    },
    response::IntoResponse,
    routing::{get, post},
    Json, Router,
};
use futures_util::{stream::StreamExt, SinkExt};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, sync::Arc};
use tokio::sync::{mpsc, RwLock};
use rand::RngExt;
use axum::extract::Multipart;
use tower_http::services::ServeDir;
use tower_http::cors::CorsLayer;
use std::path::PathBuf;
use tokio::io::AsyncWriteExt;

#[derive(Deserialize)]
struct ConnectQuery {
    device_id: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
struct RelayMessage {
    to: String,
    from: String,
    #[serde(rename = "type")]
    msg_type: String,
    ciphertext: String,
    timestamp: u64,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
struct DeviceKeys {
    identity_key: String,
    signed_prekey: String,
    signed_prekey_signature: String,
    one_time_keys: HashMap<String, String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
struct FetchKeysResponse {
    identity_key: String,
    signed_prekey: String,
    signed_prekey_signature: String,
    one_time_key: Option<(String, String)>,
}

type ClientSender = mpsc::UnboundedSender<Message>;

struct AppStateInner {
    clients: HashMap<String, ClientSender>,
    mailbox: HashMap<String, Vec<Message>>,
    keys: HashMap<String, DeviceKeys>,
    otps: HashMap<String, String>,
    last_seen: HashMap<String, u64>,
}

type AppState = Arc<RwLock<AppStateInner>>;

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt::init();

    tokio::fs::create_dir_all("uploads").await.unwrap();

    let state = Arc::new(RwLock::new(AppStateInner {
        clients: HashMap::new(),
        mailbox: HashMap::new(),
        keys: HashMap::new(),
        otps: HashMap::new(),
        last_seen: HashMap::new(),
    }));

    let app = Router::new()
        .route("/ws", get(ws_handler))
        .route("/keys/:device_id", post(upload_keys).get(fetch_keys))
        .route("/auth/request-otp", post(request_otp))
        .route("/auth/verify-otp", post(verify_otp))
        .route("/presence/:device_id", get(get_presence))
        .route("/upload", post(upload_file))
        .nest_service("/uploads", ServeDir::new("uploads"))
        .layer(CorsLayer::permissive())
        .with_state(state);

    let listener = tokio::net::TcpListener::bind("0.0.0.0:3000").await.unwrap();
    tracing::info!("Relay server listening on 0.0.0.0:3000");
    axum::serve(listener, app).await.unwrap();
}

#[derive(Deserialize)]
struct AuthRequest {
    phone: String,
}

#[derive(Deserialize)]
struct VerifyRequest {
    phone: String,
    code: String,
}

#[derive(Serialize)]
struct AuthResponse {
    success: bool,
    message: String,
}

async fn request_otp(
    State(state): State<AppState>,
    Json(payload): Json<AuthRequest>,
) -> impl IntoResponse {
    let code: String = (0..6).map(|_| {
        rand::rng().random_range(0..10).to_string()
    }).collect();
    
    // In production, send SMS here. For now, print to console.
    tracing::info!("====================================");
    tracing::info!("OTP for {}: {}", payload.phone, code);
    tracing::info!("====================================");

    state.write().await.otps.insert(payload.phone, code);
    
    Json(AuthResponse { success: true, message: "OTP Sent".to_string() })
}

async fn verify_otp(
    State(state): State<AppState>,
    Json(payload): Json<VerifyRequest>,
) -> impl IntoResponse {
    let mut state = state.write().await;
    if let Some(stored_code) = state.otps.get(&payload.phone) {
        if stored_code == &payload.code {
            state.otps.remove(&payload.phone);
            return Json(AuthResponse { success: true, message: "Verified".to_string() });
        }
    }
    
    Json(AuthResponse { success: false, message: "Invalid OTP".to_string() })
}

async fn upload_keys(
    Path(device_id): Path<String>,
    State(state): State<AppState>,
    Json(payload): Json<DeviceKeys>,
) -> impl IntoResponse {
    tracing::info!("Uploaded keys for {}", device_id);
    state.write().await.keys.insert(device_id, payload);
    axum::http::StatusCode::OK
}

#[derive(Serialize)]
struct PresenceResponse {
    online: bool,
    last_seen: Option<u64>,
}

async fn get_presence(
    Path(device_id): Path<String>,
    State(state): State<AppState>,
) -> impl IntoResponse {
    let state = state.read().await;
    let online = state.clients.contains_key(&device_id);
    let last_seen = state.last_seen.get(&device_id).copied();
    Json(PresenceResponse { online, last_seen })
}

async fn fetch_keys(
    Path(device_id): Path<String>,
    State(state): State<AppState>,
) -> impl IntoResponse {
    let mut state = state.write().await;
    if let Some(keys) = state.keys.get_mut(&device_id) {
        // Pop one one-time key if available
        let one_time_key = keys.one_time_keys.keys().next().cloned().map(|k| {
            let v = keys.one_time_keys.remove(&k).unwrap();
            (k, v)
        });

        let response = FetchKeysResponse {
            identity_key: keys.identity_key.clone(),
            signed_prekey: keys.signed_prekey.clone(),
            signed_prekey_signature: keys.signed_prekey_signature.clone(),
            one_time_key,
        };
        (axum::http::StatusCode::OK, Json(response)).into_response()
    } else {
        (axum::http::StatusCode::NOT_FOUND, "Keys not found").into_response()
    }
}

async fn ws_handler(
    ws: WebSocketUpgrade,
    Query(query): Query<ConnectQuery>,
    State(state): State<AppState>,
) -> impl IntoResponse {
    ws.on_upgrade(move |socket| handle_socket(socket, query.device_id, state))
}

async fn handle_socket(socket: WebSocket, device_id: String, state: AppState) {
    tracing::info!("Device connected: {}", device_id);

    let (mut sender, mut receiver) = socket.split();
    let (tx, mut rx) = mpsc::unbounded_channel();

    // Register client and flush mailbox
    {
        let mut state_guard = state.write().await;
        state_guard.clients.insert(device_id.clone(), tx.clone());
        if let Some(msgs) = state_guard.mailbox.remove(&device_id) {
            tracing::info!("Flushing {} offline messages to {}", msgs.len(), device_id);
            for msg in msgs {
                let _ = tx.send(msg);
            }
        }
        
        // Broadcast online presence
        let presence_msg = serde_json::json!({
            "type": "presence",
            "from": device_id.clone(),
            "online": true
        }).to_string();
        for (id, client_tx) in state_guard.clients.iter() {
            if id != &device_id {
                let _ = client_tx.send(Message::Text(presence_msg.clone()));
            }
        }
    }

    // Task to forward messages from the channel to the websocket
    let mut send_task = tokio::spawn(async move {
        while let Some(msg) = rx.recv().await {
            if sender.send(msg).await.is_err() {
                break;
            }
        }
    });

    // Task to receive messages from the websocket and route them
    let state_clone = state.clone();
    let mut recv_task = tokio::spawn(async move {
        while let Some(Ok(Message::Text(text))) = receiver.next().await {
            if let Ok(relay_msg) = serde_json::from_str::<RelayMessage>(&text) {
                let mut state_guard = state_clone.write().await;
                if let Some(target_tx) = state_guard.clients.get(&relay_msg.to) {
                    let _ = target_tx.send(Message::Text(text));
                    tracing::info!("Routed message from {} to {}", relay_msg.from, relay_msg.to);
                } else {
                    tracing::info!("Target {} offline. Buffering message.", relay_msg.to);
                    state_guard.mailbox.entry(relay_msg.to).or_default().push(Message::Text(text));
                }
            } else {
                tracing::warn!("Failed to parse message: {}", text);
            }
        }
    });

    // Wait for either task to finish (meaning connection closed)
    tokio::select! {
        _ = (&mut send_task) => recv_task.abort(),
        _ = (&mut recv_task) => send_task.abort(),
    };

    // Unregister client
    tracing::info!("Device disconnected: {}", device_id);
    let mut state_guard = state.write().await;
    state_guard.clients.remove(&device_id);
    
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64;
    state_guard.last_seen.insert(device_id.clone(), now);

    // Broadcast offline presence
    let presence_msg = serde_json::json!({
        "type": "presence",
        "from": device_id.clone(),
        "online": false,
        "last_seen": now
    }).to_string();
    
    for client_tx in state_guard.clients.values() {
        let _ = client_tx.send(Message::Text(presence_msg.clone()));
    }
}

#[derive(Serialize)]
struct UploadResponse {
    url: String,
}

async fn upload_file(mut multipart: Multipart) -> impl IntoResponse {
    let mut uploaded_url = String::new();
    while let Some(field) = multipart.next_field().await.unwrap_or(None) {
        let name = field.name().unwrap_or("").to_string();
        if name == "file" {
            let file_name = field.file_name().unwrap_or("unknown").to_string();
            let unique_name = format!("{}-{}", uuid::Uuid::new_v4(), file_name);
            let path = format!("uploads/{}", unique_name);
            let data = field.bytes().await.unwrap_or_default();
            
            let mut file = tokio::fs::File::create(&path).await.unwrap();
            file.write_all(&data).await.unwrap();
            
            uploaded_url = format!("http://127.0.0.1:3000/uploads/{}", unique_name);
            break;
        }
    }
    
    Json(UploadResponse { url: uploaded_url })
}
