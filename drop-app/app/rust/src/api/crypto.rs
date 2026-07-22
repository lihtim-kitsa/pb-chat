use vodozemac::olm::{Account, Session, AccountPickle};
use crate::api::sender_key::sender_key::{OutboundSenderKey, InboundSenderKey};
use std::collections::HashMap;
use serde::{Serialize, Deserialize};
use flutter_rust_bridge::frb;

#[frb(ignore)]
#[derive(Serialize, Deserialize, Debug)]
pub(crate) struct DeviceKeys {
    pub(crate) identity_key: String,
    pub signed_prekey: String,
    pub signed_prekey_signature: String,
    pub one_time_keys: HashMap<String, String>,
}

#[frb(ignore)]
#[derive(Serialize, Deserialize, Debug)]
pub(crate) struct FetchKeysResponse {
    pub(crate) identity_key: String,
    pub signed_prekey: String,
    pub signed_prekey_signature: String,
    pub one_time_key: Option<(String, String)>,
}

#[frb(ignore)]
pub(crate) struct CryptoStore {
    pub(crate) account: Account,
    pub(crate) outbound_groups: HashMap<String, OutboundSenderKey>,
    pub(crate) inbound_groups: HashMap<String, InboundSenderKey>,
}

impl CryptoStore {
    pub(crate) fn new() -> Self {
        let mut account = Account::new();
        account.generate_one_time_keys(100);
        CryptoStore { 
            account, 
            outbound_groups: HashMap::new(), 
            inbound_groups: HashMap::new() 
        }
    }

    pub(crate) fn from_pickle(pickle: &str) -> anyhow::Result<Self> {
        let account_pickle: AccountPickle = serde_json::from_str(pickle)?;
        let account = Account::from_pickle(account_pickle);
        Ok(CryptoStore { 
            account,
            outbound_groups: HashMap::new(),
            inbound_groups: HashMap::new()
        })
    }

    pub(crate) fn pickle(&self) -> String {
        let p = self.account.pickle();
        serde_json::to_string(&p).unwrap()
    }

    pub(crate) fn get_device_keys(&self) -> DeviceKeys {
        let identity_keys = self.account.curve25519_key().to_base64();
        let one_time_keys = self.account.one_time_keys().into_iter()
            .map(|(k, v)| (k.to_base64(), v.to_base64()))
            .collect();

        DeviceKeys {
            identity_key: identity_keys,
            signed_prekey: "".to_string(),
            signed_prekey_signature: "".to_string(),
            one_time_keys,
        }
    }

    pub(crate) fn mark_keys_as_published(&mut self) {
        self.account.mark_keys_as_published();
    }

    pub(crate) fn create_outbound_session(&mut self, identity_key: &str, one_time_key: &str) -> anyhow::Result<Session> {
        use vodozemac::Curve25519PublicKey;
        use vodozemac::olm::SessionConfig;
        let id_key = Curve25519PublicKey::from_base64(identity_key)?;
        let ot_key = Curve25519PublicKey::from_base64(one_time_key)?;
        let session = self.account.create_outbound_session(SessionConfig::version_1(), id_key, ot_key)?;
        Ok(session)
    }

    pub(crate) fn load_outbound_group_session(&mut self, group_id: String, pickle_json: &str) -> anyhow::Result<()> {
        let session = OutboundSenderKey::from_pickle(pickle_json)?;
        self.outbound_groups.insert(group_id, session);
        Ok(())
    }

    pub(crate) fn load_inbound_group_session(&mut self, session_id: String, pickle_json: &str) -> anyhow::Result<()> {
        let session = InboundSenderKey::from_pickle(pickle_json)?;
        self.inbound_groups.insert(session_id, session);
        Ok(())
    }

    pub(crate) fn create_outbound_group_session(&mut self, group_id: &str) -> (String, String, String) {
        let session = OutboundSenderKey::new();
        // Since we need to distribute it, the "session_key" is the serialized distribution message.
        // We'll use JSON encoding of the distribution message as "session_key".
        let dist_msg = session.get_distribution_message();
        let session_key = serde_json::to_string(&dist_msg).unwrap();
        let session_id = group_id.to_string(); // we just use group_id as session_id for simplicity, or generate one. In client we use group_id
        let pickle = session.to_pickle();
        self.outbound_groups.insert(group_id.to_string(), session);
        (session_id, session_key, pickle)
    }

    pub(crate) fn create_inbound_group_session(&mut self, session_id: &str, session_key_json: &str) -> anyhow::Result<(String, String)> {
        use crate::api::sender_key::sender_key::SenderKeyDistributionMessage;
        let dist_msg: SenderKeyDistributionMessage = serde_json::from_str(session_key_json)?;
        let session = InboundSenderKey::from_distribution_message(&dist_msg)?;
        let pickle = session.to_pickle();
        let sid_clone = session_id.to_string();
        self.inbound_groups.insert(session_id.to_string(), session);
        Ok((sid_clone, pickle))
    }

    pub(crate) fn encrypt_group_message(&mut self, group_id: &str, plaintext: &str) -> anyhow::Result<(String, String)> {
        if let Some(session) = self.outbound_groups.get_mut(group_id) {
            let (ciphertext, signature) = session.encrypt(plaintext)?;
            // We combine ciphertext and signature with a dot delimiter
            let combined = format!("{}.{}", ciphertext, signature);
            let pickle = session.to_pickle();
            Ok((combined, pickle))
        } else {
            anyhow::bail!("Outbound group session not found")
        }
    }

    pub(crate) fn decrypt_group_message(&mut self, session_id: &str, ciphertext_combined: &str) -> anyhow::Result<(String, String)> {
        if let Some(session) = self.inbound_groups.get_mut(session_id) {
            let parts: Vec<&str> = ciphertext_combined.split('.').collect();
            if parts.len() != 2 {
                anyhow::bail!("Invalid combined ciphertext format")
            }
            let decrypted = session.decrypt(parts[0], parts[1])?;
            let pickle = session.to_pickle();
            Ok((decrypted, pickle))
        } else {
            anyhow::bail!("Inbound group session not found")
        }
    }
}
