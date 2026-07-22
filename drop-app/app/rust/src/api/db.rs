use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use flutter_rust_bridge::frb;

#[frb(ignore)]
pub struct LocalDb {
    conn: Connection,
}

impl LocalDb {
    pub fn new<P: AsRef<Path>>(path: P) -> anyhow::Result<Self> {
        let conn = Connection::open(path)?;
        
        conn.execute(
            "CREATE TABLE IF NOT EXISTS messages (
                id TEXT PRIMARY KEY,
                conversation_id TEXT,
                sender_id TEXT,
                body TEXT,
                sent_at INTEGER,
                reply_to_id TEXT,
                reactions TEXT,
                expires_at INTEGER,
                file_path TEXT,
                status INTEGER DEFAULT 0
            )",
            [],
        )?;
        
        // Migrations for existing DBs
        let _ = conn.execute("ALTER TABLE messages ADD COLUMN reply_to_id TEXT", []);
        let _ = conn.execute("ALTER TABLE messages ADD COLUMN reactions TEXT", []);
        let _ = conn.execute("ALTER TABLE messages ADD COLUMN expires_at INTEGER", []);
        let _ = conn.execute("ALTER TABLE messages ADD COLUMN file_path TEXT", []);
        let _ = conn.execute("ALTER TABLE messages ADD COLUMN status INTEGER DEFAULT 0", []);
        
        
        conn.execute(
            "CREATE TABLE IF NOT EXISTS account (
                id INTEGER PRIMARY KEY,
                device_id TEXT,
                vodozemac_pickle TEXT
            )",
            [],
        )?;
        
        conn.execute(
            "CREATE TABLE IF NOT EXISTS sessions (
                target_device_id TEXT PRIMARY KEY,
                session_pickle TEXT
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS contacts (
                id TEXT PRIMARY KEY,
                status_message TEXT
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS groups (
                id TEXT PRIMARY KEY,
                name TEXT,
                members TEXT
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS group_sessions (
                session_id TEXT PRIMARY KEY,
                group_id TEXT,
                pickle TEXT,
                is_outbound INTEGER
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS user_profile (
                phone TEXT PRIMARY KEY,
                name TEXT,
                about TEXT,
                avatar_path TEXT
            )",
            [],
        )?;

        Ok(LocalDb { conn })
    }

    pub fn get_account_pickle(&self) -> anyhow::Result<Option<(String, String)>> {
        let mut stmt = self.conn.prepare("SELECT device_id, vodozemac_pickle FROM account WHERE id = 1")?;
        let account = stmt.query_row([], |row| {
            Ok((row.get(0)?, row.get(1)?))
        }).optional()?;
        Ok(account)
    }

    pub fn save_account_pickle(&self, device_id: &str, pickle: &str) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO account (id, device_id, vodozemac_pickle) VALUES (1, ?1, ?2)
             ON CONFLICT(id) DO UPDATE SET device_id = ?1, vodozemac_pickle = ?2",
            params![device_id, pickle],
        )?;
        Ok(())
    }

    pub fn get_session_pickle(&self, target_device_id: &str) -> anyhow::Result<Option<String>> {
        let mut stmt = self.conn.prepare("SELECT session_pickle FROM sessions WHERE target_device_id = ?1")?;
        let pickle = stmt.query_row(params![target_device_id], |row| row.get(0)).optional()?;
        Ok(pickle)
    }

    pub fn save_session_pickle(&self, target_device_id: &str, pickle: &str) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO sessions (target_device_id, session_pickle) VALUES (?1, ?2)
             ON CONFLICT(target_device_id) DO UPDATE SET session_pickle = ?2",
            params![target_device_id, pickle],
        )?;
        Ok(())
    }

    pub fn save_message(&self, id: &str, conversation_id: &str, sender_id: &str, body: &str, sent_at: u64, reply_to_id: Option<String>, expires_at: Option<u64>, file_path: Option<String>, status: i32) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO messages (id, conversation_id, sender_id, body, sent_at, reply_to_id, reactions, expires_at, file_path, status) VALUES (?1, ?2, ?3, ?4, ?5, ?6, '[]', ?7, ?8, ?9)",
            params![id, conversation_id, sender_id, body, sent_at, reply_to_id, expires_at, file_path, status],
        )?;
        Ok(())
    }

    pub fn update_message_status(&self, id: &str, status: i32) -> anyhow::Result<()> {
        self.conn.execute(
            "UPDATE messages SET status = ?1 WHERE id = ?2 AND status < ?1",
            params![status, id],
        )?;
        Ok(())
    }

    pub fn delete_message(&self, id: &str) -> anyhow::Result<()> {
        self.conn.execute(
            "UPDATE messages SET body = 'This message was deleted', status = -1, file_path = NULL WHERE id = ?1",
            params![id],
        )?;
        Ok(())
    }

    pub fn add_reaction(&self, message_id: &str, sender_id: &str, reaction: &str) -> anyhow::Result<()> {
        let mut stmt = self.conn.prepare("SELECT reactions FROM messages WHERE id = ?1")?;
        let reactions_str: Option<String> = stmt.query_row(params![message_id], |row| row.get(0)).optional()?;
        
        if let Some(r_str) = reactions_str {
            let mut reactions: Vec<String> = serde_json::from_str(&r_str).unwrap_or_default();
            let new_reaction = format!("{}:{}", sender_id, reaction);
            if !reactions.contains(&new_reaction) {
                reactions.push(new_reaction);
                let new_r_str = serde_json::to_string(&reactions)?;
                self.conn.execute("UPDATE messages SET reactions = ?1 WHERE id = ?2", params![new_r_str, message_id])?;
            }
        }
        Ok(())
    }

    pub fn get_messages(&self, conversation_id: &str) -> anyhow::Result<Vec<(String, String, String, String, u64, Option<String>, Option<String>, Option<u64>, Option<String>, i32)>> {
        let mut stmt = self.conn.prepare("SELECT id, conversation_id, sender_id, body, sent_at, reply_to_id, reactions, expires_at, file_path, status FROM messages WHERE conversation_id = ?1 ORDER BY sent_at ASC")?;
        let rows = stmt.query_map(params![conversation_id], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get(5)?,
                row.get(6)?,
                row.get(7)?,
                row.get(8)?,
                row.get(9).unwrap_or(0),
            ))
        })?;
        
        let mut msgs = Vec::new();
        for r in rows {
            msgs.push(r?);
        }
        Ok(msgs)
    }

    pub fn clean_expired_messages(&self, current_time: u64) -> anyhow::Result<()> {
        self.conn.execute(
            "DELETE FROM messages WHERE expires_at IS NOT NULL AND expires_at <= ?1",
            params![current_time],
        )?;
        Ok(())
    }

    pub fn save_user_profile(&self, phone: &str, name: &str, about: &str, avatar_path: Option<String>) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO user_profile (phone, name, about, avatar_path) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(phone) DO UPDATE SET name = ?2, about = ?3, avatar_path = ?4",
            params![phone, name, about, avatar_path],
        )?;
        Ok(())
    }

    pub fn get_user_profile(&self, phone: &str) -> anyhow::Result<Option<(String, String, Option<String>)>> {
        let mut stmt = self.conn.prepare("SELECT name, about, avatar_path FROM user_profile WHERE phone = ?1")?;
        let profile = stmt.query_row(params![phone], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        }).optional()?;
        Ok(profile)
    }

    pub fn set_contact_status(&self, id: &str, status: &str) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO contacts (id, status_message) VALUES (?1, ?2)
             ON CONFLICT(id) DO UPDATE SET status_message = ?2",
            params![id, status],
        )?;
        Ok(())
    }

    pub fn get_contact_status(&self, id: &str) -> anyhow::Result<Option<String>> {
        let mut stmt = self.conn.prepare("SELECT status_message FROM contacts WHERE id = ?1")?;
        let status = stmt.query_row(params![id], |row| row.get(0)).optional()?;
        Ok(status)
    }
    pub fn save_group(&self, id: &str, name: &str, members_json: &str) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO groups (id, name, members) VALUES (?1, ?2, ?3)
             ON CONFLICT(id) DO UPDATE SET name = ?2, members = ?3",
            params![id, name, members_json],
        )?;
        Ok(())
    }

    pub fn get_groups(&self) -> anyhow::Result<Vec<(String, String, String)>> {
        let mut stmt = self.conn.prepare("SELECT id, name, members FROM groups")?;
        let groups = stmt.query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?
        .collect::<Result<Vec<_>, _>>()?;
        Ok(groups)
    }

    pub fn save_group_session(&self, session_id: &str, group_id: &str, pickle: &str, is_outbound: bool) -> anyhow::Result<()> {
        self.conn.execute(
            "INSERT INTO group_sessions (session_id, group_id, pickle, is_outbound) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(session_id) DO UPDATE SET pickle = ?3",
            params![session_id, group_id, pickle, is_outbound as i32],
        )?;
        Ok(())
    }

    pub fn get_group_sessions(&self) -> anyhow::Result<Vec<(String, String, String, bool)>> {
        let mut stmt = self.conn.prepare("SELECT session_id, group_id, pickle, is_outbound FROM group_sessions")?;
        let sessions = stmt.query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get::<_, i32>(3)? == 1))
        })?
        .collect::<Result<Vec<_>, _>>()?;
        Ok(sessions)
    }
}
