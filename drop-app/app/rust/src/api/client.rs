use flutter_rust_bridge::frb;
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use tokio::sync::{mpsc, Mutex};
use tokio_tungstenite::{connect_async, tungstenite::protocol::Message as WsMessage};
use crate::api::db::LocalDb;
use crate::api::crypto::{CryptoStore, DeviceKeys};
use base64::{Engine as _, engine::general_purpose::STANDARD as base64_standard};

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ChatMessage {
    pub to: String,
    pub from: String,
    #[serde(rename = "type")]
    pub msg_type: String,
    pub ciphertext: String,
    pub timestamp: u64,
    pub id: String, // added to track messages
    pub reply_to_id: Option<String>,
    pub reactions: Option<String>,
    pub expires_at: Option<u64>,
    pub file_path: Option<String>,
    pub status: i32,
    pub online: Option<bool>,
    pub last_seen: Option<u64>,
}

#[derive(Deserialize, Debug, Clone)]
#[serde(untagged)]
enum ServerMessage {
    Presence {
        #[serde(rename = "type")]
        msg_type: String, // "presence"
        from: String,
        online: bool,
        last_seen: Option<u64>,
    },
    Encrypted {
        to: String,
        from: String,
        #[serde(rename = "type")]
        msg_type: String,
        ciphertext: String,
        timestamp: u64,
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct DecryptedPayload {
    pub msg_type: String, // "text" or "reaction"
    pub body: String,     // message text or reaction emoji
    pub reply_to_id: Option<String>,
    pub target_message_id: Option<String>, // for reactions
    pub expires_at: Option<u64>,
    pub file_path: Option<String>,
}

#[frb(opaque)]
pub struct ChatClient {
    device_id: String,
    sender: mpsc::UnboundedSender<ChatMessage>,
    receiver: Arc<Mutex<Option<mpsc::UnboundedReceiver<ChatMessage>>>>,
    db: Arc<Mutex<LocalDb>>,
    crypto: Arc<Mutex<CryptoStore>>,
}

impl ChatClient {
    pub async fn connect(
        url: String,
        device_id: String,
        db_path: String,
    ) -> anyhow::Result<ChatClient> {
        // Initialize DB and Crypto
        let db = LocalDb::new(&db_path)?;
        let mut crypto = if let Some((stored_id, pickle)) = db.get_account_pickle()? {
            if stored_id == device_id {
                CryptoStore::from_pickle(&pickle)?
            } else {
                CryptoStore::new()
            }
        } else {
            CryptoStore::new()
        };

        db.save_account_pickle(&device_id, &crypto.pickle())?;

        let group_sessions = db.get_group_sessions()?;
        for (session_id, group_id, pickle, is_outbound) in group_sessions {
            if is_outbound {
                let _ = crypto.load_outbound_group_session(group_id, &pickle);
            } else {
                let _ = crypto.load_inbound_group_session(session_id, &pickle);
            }
        }


        // Connect WebSocket
        let connect_url = format!("{}?device_id={}", url, device_id);
        let (ws_stream, _) = connect_async(&connect_url).await?;
        let (mut write, mut read) = ws_stream.split();

        // Upload keys (In a real app, this should happen via HTTP POST to the Relay)
        let keys = crypto.get_device_keys();
        let client = reqwest::Client::new();
        let keys_url = url.replace("ws://", "http://").replace("/ws", &format!("/keys/{}", device_id));
        let _ = client.post(&keys_url).json(&keys).send().await;
        crypto.mark_keys_as_published();
        db.save_account_pickle(&device_id, &crypto.pickle())?;

        let (tx_out, mut rx_out) = mpsc::unbounded_channel::<ChatMessage>();
        let (tx_in, rx_in) = mpsc::unbounded_channel::<ChatMessage>();

        tokio::spawn(async move {
            while let Some(msg) = rx_out.recv().await {
                if let Ok(json) = serde_json::to_string(&msg) {
                    let _ = write.send(WsMessage::Text(json)).await;
                }
            }
        });

        let db_arc = Arc::new(Mutex::new(db));
        let crypto_arc = Arc::new(Mutex::new(crypto));

        // Receive Loop
        let db_clone = Arc::clone(&db_arc);
        let crypto_clone = Arc::clone(&crypto_arc);
        let tx_in_clone = tx_in.clone();

        let url_clone = url.clone();

        tokio::spawn(async move {
            while let Some(msg) = read.next().await {
                if let Ok(WsMessage::Text(text)) = msg {
                    if let Ok(server_msg) = serde_json::from_str::<ServerMessage>(&text) {
                        match server_msg {
                            ServerMessage::Presence { msg_type, from, online, last_seen } => {
                                // Forward presence to UI
                                let presence_msg = ChatMessage {
                                    to: "".to_string(),
                                    from: from.clone(),
                                    msg_type: msg_type,
                                    ciphertext: "".to_string(),
                                    timestamp: 0,
                                    id: format!("presence_{}", from),
                                    reply_to_id: None,
                                    reactions: None,
                                    expires_at: None,
                                    file_path: None,
                                    status: 0,
                                    online: Some(online),
                                    last_seen: last_seen,
                                };
                                let _ = tx_in_clone.send(presence_msg);
                            }
                            ServerMessage::Encrypted { to: _to, from, msg_type, ciphertext, timestamp } => {
                                let mut crypto_guard = crypto_clone.lock().await;
                                let db_guard = db_clone.lock().await;
                        
                        use vodozemac::Curve25519PublicKey;
                                use vodozemac::olm::{OlmMessage, PreKeyMessage, Message as NormalMessage, SessionConfig};
                                
                                let ciphertext_bytes = match base64_standard.decode(&ciphertext) {
                            Ok(b) => b,
                            Err(_) => continue,
                        };

                        // Note: For existing sessions, sender_id_key is not needed to decrypt.
                                // For new inbound sessions, we will dynamically fetch it from the server.

                                let olm_msg = match msg_type.as_str() {
                            "prekey" => {
                                if let Ok(m) = PreKeyMessage::try_from(ciphertext_bytes) {
                                    OlmMessage::PreKey(m)
                                } else { continue; }
                            }
                            "normal" => {
                                if let Ok(m) = NormalMessage::try_from(ciphertext_bytes) {
                                    OlmMessage::Normal(m)
                                } else { continue; }
                            }
                            _ => continue,
                        };

                                let plaintext = if let OlmMessage::PreKey(ref pkm) = olm_msg {
                                    // Incoming new session, we need sender's identity key
                                    let keys_url = url_clone.replace("ws://", "http://").replace("/ws", &format!("/keys/{}", from));
                            let client = reqwest::Client::new();
                            if let Ok(resp) = client.get(&keys_url).send().await {
                                if let Ok(keys) = resp.json::<crate::api::crypto::FetchKeysResponse>().await {
                                    if let Ok(sender_id_key) = Curve25519PublicKey::from_base64(&keys.identity_key) {
                                        if let Ok(vodozemac::olm::InboundCreationResult { session, plaintext }) = 
                                            crypto_guard.account.create_inbound_session(SessionConfig::version_1(), sender_id_key, pkm) 
                                        {
                                                    // Save session
                                                    if let Ok(p) = serde_json::to_string(&session.pickle()) {
                                                        let _ = db_guard.save_session_pickle(&from, &p);
                                                    }
                                            plaintext
                                        } else { continue; }
                                    } else { continue; }
                                } else { continue; }
                            } else { continue; }
                                } else {
                                    // Existing session
                                    if let Ok(Some(pickle)) = db_guard.get_session_pickle(&from) {
                                if let Ok(session_pickle) = serde_json::from_str::<vodozemac::olm::SessionPickle>(&pickle) {
                                    let mut session = vodozemac::olm::Session::from_pickle(session_pickle);
                                    if let Ok(plaintext) = session.decrypt(&olm_msg) {
                                                if let Ok(p) = serde_json::to_string(&session.pickle()) {
                                                    let _ = db_guard.save_session_pickle(&from, &p);
                                                }
                                        plaintext
                                    } else {
                                        continue;
                                    }
                                } else { continue; }
                            } else { continue; }
                        };
                        
                                if let Ok(text) = String::from_utf8(plaintext) {
                                    // We have successfully decrypted it!
                                    let msg_id = format!("{}_{}", from, timestamp);
                            
                            // Try to parse it as JSON DecryptedPayload
                            if let Ok(payload) = serde_json::from_str::<DecryptedPayload>(&text) {
                                if payload.msg_type == "group_session_key" {
                                    if let Ok(data) = serde_json::from_str::<serde_json::Value>(&payload.body) {
                                        if let (Some(g_id), Some(s_id), Some(s_key), Some(name), Some(members)) = (
                                            data["group_id"].as_str(),
                                            data["session_id"].as_str(),
                                            data["session_key"].as_str(),
                                            data["name"].as_str(),
                                            data["members"].as_str()
                                        ) {
                                            // Save group
                                            let _ = db_guard.save_group(g_id, name, members);
                                            // Create inbound group session
                                            if let Ok((sid, pickle)) = crypto_guard.create_inbound_group_session(s_id, s_key) {
                                                let _ = db_guard.save_group_session(g_id, &sid, &pickle, false);
                                            }
                                        }
                                    }
                                } else if payload.msg_type == "reaction" {
                                    if let Some(target_id) = payload.target_message_id {
                                                let _ = db_guard.add_reaction(&target_id, &from, &payload.body);
                                                // Still send to UI so it can update live
                                                let decrypted_msg = ChatMessage {
                                                    to: _to.clone(),
                                                    from: from.clone(),
                                                    msg_type: payload.msg_type,
                                                    ciphertext: payload.body,
                                                    timestamp,
                                                    id: msg_id,
                                                    reply_to_id: None,
                                                    reactions: None,
                                                    expires_at: None,
                                                    file_path: None,
                                                    status: 0,
                                                    online: None,
                                                    last_seen: None,
                                                };
                                                let _ = tx_in_clone.send(decrypted_msg);
                                    }
                                } else if payload.msg_type == "group_message" {
                                    // payload.body is a JSON containing group_id and ciphertext
                                    if let Ok(data) = serde_json::from_str::<serde_json::Value>(&payload.body) {
                                        if let (Some(g_id), Some(ciphertext)) = (data["group_id"].as_str(), data["ciphertext"].as_str()) {
                                            // We use g_id as session_id for simplicity (since we used it for outbound session id)
                                            // Decrypt the group message
                                            if let Ok((decrypted_text, pickle)) = crypto_guard.decrypt_group_message(g_id, ciphertext) {
                                                // Save the updated pickle to ratcheted state
                                                let _ = db_guard.save_group_session(g_id, g_id, &pickle, false);
                                                
                                                // See if it's a JSON payload from Sender
                                                let (final_type, final_body, reply_id, filepath) = if let Ok(inner) = serde_json::from_str::<DecryptedPayload>(&decrypted_text) {
                                                    (inner.msg_type, inner.body, inner.reply_to_id, inner.file_path)
                                                } else {
                                                    ("text".to_string(), decrypted_text, None, None)
                                                };
                                                
                                                let _ = db_guard.save_message(&msg_id, g_id, &from, &final_body, timestamp, reply_id.clone(), None, filepath.clone(), 0);
                                                let decrypted_msg = ChatMessage {
                                                    to: g_id.to_string(), // In group UI, 'to' can be group id
                                                    from: from.clone(),
                                                    msg_type: final_type,
                                                    ciphertext: final_body,
                                                    timestamp,
                                                    id: msg_id.clone(),
                                                    reply_to_id: reply_id,
                                                    reactions: Some("[]".to_string()),
                                                    expires_at: None,
                                                    file_path: filepath,
                                                    status: 0,
                                                    online: None,
                                                    last_seen: None,
                                                };
                                                let _ = tx_in_clone.send(decrypted_msg);
                                            }
                                        }
                                    }
                                } else if payload.msg_type == "delete" {
                                    if let Some(target_id) = payload.target_message_id {
                                        let _ = db_guard.delete_message(&target_id);
                                        let decrypted_msg = ChatMessage {
                                            to: _to.clone(),
                                            from: from.clone(),
                                            msg_type: payload.msg_type,
                                            ciphertext: payload.body,
                                            timestamp,
                                            id: msg_id,
                                            reply_to_id: None,
                                            reactions: None,
                                            expires_at: None,
                                            file_path: None,
                                            status: 0,
                                            online: None,
                                            last_seen: None,
                                        };
                                        let _ = tx_in_clone.send(decrypted_msg);
                                    }
                                } else if payload.msg_type.starts_with("webrtc") {
                                    // WebRTC signaling
                                        let decrypted_msg = ChatMessage {
                                            to: _to.clone(),
                                            from: from.clone(),
                                            msg_type: payload.msg_type,
                                            ciphertext: payload.body,
                                            timestamp,
                                            id: msg_id,
                                            reply_to_id: None,
                                            reactions: None,
                                            expires_at: None,
                                            file_path: payload.file_path,
                                            status: 0,
                                            online: None,
                                            last_seen: None,
                                        };
                                        let _ = tx_in_clone.send(decrypted_msg);
                                        } else if payload.msg_type == "receipt" {
                                            // Handle receipt (e.g. body contains target_message_id and status)
                                            // Format: "target_message_id|status"
                                            let parts: Vec<&str> = payload.body.split('|').collect();
                                            if parts.len() == 2 {
                                                if let Ok(status) = parts[1].parse::<i32>() {
                                                    let _ = db_guard.update_message_status(parts[0], status);
                                                }
                                            }
                                            let decrypted_msg = ChatMessage {
                                                to: _to.clone(),
                                                from: from.clone(),
                                                msg_type: "receipt".to_string(),
                                                ciphertext: payload.body,
                                                timestamp,
                                                id: msg_id,
                                                reply_to_id: None,
                                                reactions: None,
                                                expires_at: None,
                                                file_path: None,
                                                status: 0,
                                                online: None,
                                                last_seen: None,
                                            };
                                            let _ = tx_in_clone.send(decrypted_msg);
                                        } else if payload.msg_type == "typing" {
                                            // Handle typing indicator
                                            let decrypted_msg = ChatMessage {
                                                to: _to.clone(),
                                                from: from.clone(),
                                                msg_type: "typing".to_string(),
                                                ciphertext: payload.body, // "true" or "false"
                                                timestamp,
                                                id: msg_id,
                                                reply_to_id: None,
                                                reactions: None,
                                                expires_at: None,
                                                file_path: None,
                                                status: 0,
                                                online: None,
                                                last_seen: None,
                                            };
                                            let _ = tx_in_clone.send(decrypted_msg);
                                        } else {
                                            // Normal text message
                                            let _ = db_guard.save_message(&msg_id, &from, &from, &payload.body, timestamp, payload.reply_to_id.clone(), payload.expires_at, payload.file_path.clone(), 0);
                                            let decrypted_msg = ChatMessage {
                                                to: _to.clone(),
                                                from: from.clone(),
                                                msg_type: "text".to_string(),
                                                ciphertext: payload.body,
                                                timestamp,
                                                id: msg_id,
                                                reply_to_id: payload.reply_to_id,
                                                reactions: Some("[]".to_string()),
                                                expires_at: payload.expires_at,
                                                file_path: payload.file_path,
                                                status: 0,
                                                online: None,
                                                last_seen: None,
                                            };
                                            let _ = tx_in_clone.send(decrypted_msg);
                                        }
                                    } else {
                                        // Fallback for old plaintext messages during dev
                                        let _ = db_guard.save_message(&msg_id, &from, &from, &text, timestamp, None, None, None, 0);
                                        let decrypted_msg = ChatMessage {
                                            to: _to.clone(),
                                            from: from.clone(),
                                            msg_type: "text".to_string(),
                                            ciphertext: text,
                                            timestamp,
                                            id: msg_id,
                                            reply_to_id: None,
                                            reactions: Some("[]".to_string()),
                                            expires_at: None,
                                            file_path: None,
                                            status: 0,
                                            online: None,
                                            last_seen: None,
                                        };
                                        let _ = tx_in_clone.send(decrypted_msg);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });

        Ok(ChatClient {
            device_id,
            sender: tx_out,
            receiver: Arc::new(Mutex::new(Some(rx_in))),
            db: db_arc,
            crypto: crypto_arc,
        })
    }

    pub async fn start_listening(&self, message_sink: crate::frb_generated::StreamSink<ChatMessage>) {
        let mut rx_guard = self.receiver.lock().await;
        if let Some(mut rx) = rx_guard.take() {
            tokio::spawn(async move {
                while let Some(msg) = rx.recv().await {
                    let _ = message_sink.add(msg);
                }
            });
        }
    }

    
    pub async fn create_group(&self, url: String, name: String, members: Vec<String>) -> anyhow::Result<String> {
        let group_id = uuid::Uuid::new_v4().to_string();
        let members_json = serde_json::to_string(&members)?;
        
        let db_guard = self.db.lock().await;
        db_guard.save_group(&group_id, &name, &members_json)?;
        
        let mut crypto_guard = self.crypto.lock().await;
        let (session_id, session_key, pickle) = crypto_guard.create_outbound_group_session(&group_id);
        
        db_guard.save_group_session(&group_id, &group_id, &pickle, true)?;
        
        // Send the group_session_key via Olm to each member
        let session_payload = serde_json::json!({
            "group_id": group_id,
            "session_id": session_id,
            "session_key": session_key,
            "name": name,
            "members": members_json
        }).to_string();

        drop(db_guard);
        drop(crypto_guard);

        for member in members {
            if member != self.device_id {
                let payload = DecryptedPayload {
                    msg_type: "group_session_key".to_string(),
                    body: session_payload.clone(),
                    reply_to_id: None,
                    target_message_id: None,
                    expires_at: None,
                    file_path: None,
                };
                let _ = self.send_encrypted_payload(url.clone(), member, payload).await;
            }
        }
        
        Ok(group_id)
    }

    pub async fn send_group_message(&self, group_id: String, plaintext: String) -> anyhow::Result<()> {
        let db_guard = self.db.lock().await;
        let mut crypto_guard = self.crypto.lock().await;
        
        let (ciphertext, pickle) = crypto_guard.encrypt_group_message(&group_id, &plaintext)?;
        db_guard.save_group_session(&group_id, &group_id, &pickle, true)?;
        
        let msg_id = uuid::Uuid::new_v4().to_string();
        let sent_at = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64;
        db_guard.save_message(&msg_id, &group_id, &self.device_id, &plaintext, sent_at, None, None, None, 0)?;

        // we don't have members list easily, let's fetch it from db
        let groups = db_guard.get_groups()?;
        let mut members = vec![];
        for (g_id, _, g_members) in groups {
            if g_id == group_id {
                if let Ok(m) = serde_json::from_str::<Vec<String>>(&g_members) {
                    members = m;
                }
                break;
            }
        }
        
        let wrapped_payload = serde_json::json!({
            "group_id": group_id,
            "ciphertext": ciphertext
        }).to_string();

        let tx_out = self.sender.clone();
        for member in members {
            if member != self.device_id {
                let relay_msg = ChatMessage {
                    to: member.clone(),
                    from: self.device_id.clone(),
                    msg_type: "group_message".to_string(),
                    ciphertext: wrapped_payload.clone(),
                    timestamp: sent_at,
                    id: msg_id.clone(),
                    reply_to_id: None,
                    reactions: None,
                    expires_at: None,
                    file_path: None,
                    status: 0,
                    online: None,
                    last_seen: None,
                };
                let _ = tx_out.send(relay_msg);
            }
        }

        Ok(())
    }

    pub async fn get_groups(&self) -> anyhow::Result<Vec<(String, String, String)>> {
        let db_guard = self.db.lock().await;
        db_guard.get_groups()
    }

    pub async fn send_message(&self, url: String, target_device_id: String, plaintext: String, reply_to_id: Option<String>, expires_at: Option<u64>, file_path: Option<String>) -> anyhow::Result<()> {
        let msg_type = if file_path.is_some() { "file" } else { "text" };
        let payload = DecryptedPayload {
            msg_type: msg_type.to_string(),
            body: plaintext.clone(),
            reply_to_id: reply_to_id.clone(),
            target_message_id: None,
            expires_at,
            file_path,
        };
        self.send_encrypted_payload(url, target_device_id, payload).await
    }

    pub async fn send_receipt(&self, url: String, target_device_id: String, target_message_id: String, status: i32) -> anyhow::Result<()> {
        let payload = DecryptedPayload {
            msg_type: "receipt".to_string(),
            body: format!("{}|{}", target_message_id, status),
            reply_to_id: None,
            target_message_id: None,
            expires_at: None,
            file_path: None,
        };
        self.send_encrypted_payload(url, target_device_id, payload).await
    }

    pub async fn send_typing_indicator(&self, url: String, target_device_id: String, is_typing: bool) -> anyhow::Result<()> {
        let payload = DecryptedPayload {
            msg_type: "typing".to_string(),
            body: if is_typing { "true".to_string() } else { "false".to_string() },
            reply_to_id: None,
            target_message_id: None,
            expires_at: None,
            file_path: None,
        };
        self.send_encrypted_payload(url, target_device_id, payload).await
    }

    pub async fn send_reaction(&self, url: String, target_device_id: String, target_message_id: String, reaction: String) -> anyhow::Result<()> {
        let payload = DecryptedPayload {
            msg_type: "reaction".to_string(),
            body: reaction,
            reply_to_id: None,
            target_message_id: Some(target_message_id),
            expires_at: None,
            file_path: None,
        };
        self.send_encrypted_payload(url, target_device_id, payload).await
    }

    pub async fn send_delete_message(&self, url: String, target_device_id: String, target_message_id: String, for_everyone: bool) -> anyhow::Result<()> {
        if for_everyone {
            let payload = DecryptedPayload {
                msg_type: "delete".to_string(),
                body: "tombstone".to_string(),
                reply_to_id: None,
                target_message_id: Some(target_message_id.clone()),
                expires_at: None,
                file_path: None,
            };
            self.send_encrypted_payload(url, target_device_id, payload).await?;
        }
        
        // Delete locally
        let db_guard = self.db.lock().await;
        db_guard.delete_message(&target_message_id)?;
        Ok(())
    }

    pub async fn send_webrtc_signal(&self, url: String, target_device_id: String, signal_type: String, body: String) -> anyhow::Result<()> {
        let payload = DecryptedPayload {
            msg_type: signal_type,
            body,
            reply_to_id: None,
            target_message_id: None,
            expires_at: None,
            file_path: None,
        };
        self.send_encrypted_payload(url, target_device_id, payload).await
    }

    async fn send_encrypted_payload(&self, url: String, target_device_id: String, payload: DecryptedPayload) -> anyhow::Result<()> {
        let mut crypto_guard = self.crypto.lock().await;
        let db_guard = self.db.lock().await;

        use vodozemac::olm::{Session, SessionPickle, OlmMessage, PreKeyMessage, Message as NormalMessage};

        let mut session = if let Ok(Some(pickle_str)) = db_guard.get_session_pickle(&target_device_id) {
            let p: SessionPickle = serde_json::from_str(&pickle_str)?;
            Session::from_pickle(p)
        } else {
            // Need to fetch keys
            let keys_url = url.replace("ws://", "http://").replace("/ws", &format!("/keys/{}", target_device_id));
            let client = reqwest::Client::new();
            let resp = client.get(&keys_url).send().await?;
            if !resp.status().is_success() {
                return Err(anyhow::anyhow!("Target device has not registered its keys with the relay server."));
            }
            let resp_json = resp.json::<crate::api::crypto::FetchKeysResponse>().await?;
            let ot_key = resp_json.one_time_key.ok_or_else(|| anyhow::anyhow!("No OTK found"))?.1;
            crypto_guard.create_outbound_session(&resp_json.identity_key, &ot_key)?
        };

        let payload_json = serde_json::to_string(&payload)?;
        let olm_msg = session.encrypt(&payload_json).map_err(|e| anyhow::anyhow!("Encryption failed: {}", e))?;
        let pickle_str = serde_json::to_string(&session.pickle())?;
        db_guard.save_session_pickle(&target_device_id, &pickle_str)?;

        let (msg_type, ciphertext) = match olm_msg {
            OlmMessage::PreKey(m) => ("prekey", m.to_bytes()),
            OlmMessage::Normal(m) => ("normal", m.to_bytes()),
        };

        let timestamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
        let msg_id = format!("{}_{}", self.device_id, timestamp);

        let relay_msg = ChatMessage {
            to: target_device_id.clone(),
            from: self.device_id.clone(), 
            msg_type: msg_type.to_string(),
            ciphertext: base64_standard.encode(ciphertext),
            timestamp,
            id: msg_id.clone(),
            reply_to_id: payload.reply_to_id.clone(),
            reactions: Some("[]".to_string()),
            expires_at: payload.expires_at,
            file_path: payload.file_path.clone(),
            status: 0,
            online: None,
            last_seen: None,
        };

        // Save our sent message locally if it's text
        if payload.msg_type == "text" || payload.msg_type == "file" {
            db_guard.save_message(&msg_id, &target_device_id, &self.device_id, &payload.body, timestamp, payload.reply_to_id, payload.expires_at, payload.file_path, 0)?;
        } else if payload.msg_type == "reaction" {
            if let Some(target_id) = payload.target_message_id {
                db_guard.add_reaction(&target_id, &self.device_id, &payload.body)?;
            }
        }

        self.sender.send(relay_msg).map_err(|_| anyhow::anyhow!("Failed to send to channel"))?;
        Ok(())
    }

    pub async fn get_history(&self, target_device_id: String) -> anyhow::Result<Vec<ChatMessage>> {
        let db_guard = self.db.lock().await;
        let msgs = db_guard.get_messages(&target_device_id)?;
        
        let mut chat_msgs = Vec::new();
        for (id, _, sender_id, body, sent_at, reply_to_id, reactions, expires_at, file_path, status) in msgs {
            chat_msgs.push(ChatMessage {
                to: target_device_id.clone(),
                from: sender_id,
                msg_type: "normal".to_string(),
                ciphertext: body,
                timestamp: sent_at,
                id,
                reply_to_id,
                reactions,
                expires_at,
                file_path,
                status,
                online: None,
                last_seen: None,
            });
        }
        Ok(chat_msgs)
    }

    pub async fn clean_expired_messages(&self) -> anyhow::Result<()> {
        let db_guard = self.db.lock().await;
        let current_time = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
        db_guard.clean_expired_messages(current_time)?;
        Ok(())
    }

    pub async fn get_contact_status(&self, id: String) -> anyhow::Result<Option<String>> {
        let db_guard = self.db.lock().await;
        db_guard.get_contact_status(&id)
    }

    pub async fn set_contact_status(&self, id: String, status: String) -> anyhow::Result<()> {
        let db_guard = self.db.lock().await;
        db_guard.set_contact_status(&id, &status)?;
        Ok(())
    }

    pub async fn save_profile(&self, name: String, about: String, avatar_path: Option<String>) -> anyhow::Result<()> {
        let db_guard = self.db.lock().await;
        db_guard.save_user_profile(&self.device_id, &name, &about, avatar_path)?;
        Ok(())
    }

    pub async fn get_profile(&self) -> anyhow::Result<Option<(String, String, Option<String>)>> {
        let db_guard = self.db.lock().await;
        db_guard.get_user_profile(&self.device_id)
    }
}

pub async fn request_otp(url: String, phone: String) -> anyhow::Result<()> {
    let client = reqwest::Client::new();
    let resp = client.post(format!("{}/auth/request-otp", url.replace("ws://", "http://").replace("/ws", "")))
        .json(&serde_json::json!({ "phone": phone }))
        .send()
        .await?;
    
    if resp.status().is_success() {
        Ok(())
    } else {
        Err(anyhow::anyhow!("Failed to request OTP"))
    }
}

pub async fn verify_otp(url: String, phone: String, code: String) -> anyhow::Result<bool> {
    let client = reqwest::Client::new();
    let resp = client.post(format!("{}/auth/verify-otp", url.replace("ws://", "http://").replace("/ws", "")))
        .json(&serde_json::json!({ "phone": phone, "code": code }))
        .send()
        .await?;
    
    if resp.status().is_success() {
        let json: serde_json::Value = resp.json().await?;
        Ok(json["success"].as_bool().unwrap_or(false))
    } else {
        Err(anyhow::anyhow!("Failed to verify OTP"))
    }
}
