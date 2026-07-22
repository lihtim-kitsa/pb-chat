pub mod sender_key {
    use ed25519_dalek::{SigningKey, Signer, VerifyingKey, Signature, Verifier};
    use hmac::{Hmac, Mac};
    use sha2::Sha256;
    use aes_gcm::{Aes256Gcm, Key, Nonce, aead::{Aead, KeyInit}};
    use rand_core::{OsRng, RngCore};
    use serde::{Serialize, Deserialize};
    use base64::{Engine as _, engine::general_purpose::STANDARD};

    type HmacSha256 = Hmac<Sha256>;

    #[derive(Clone)]
    pub struct OutboundSenderKey {
        pub chain_key: [u8; 32],
        pub signing_key: SigningKey,
    }

    #[derive(Clone)]
    pub struct InboundSenderKey {
        pub chain_key: [u8; 32],
        pub verifying_key: VerifyingKey,
    }

    #[derive(Serialize, Deserialize, Clone)]
    pub struct SenderKeyDistributionMessage {
        pub chain_key: String, // base64
        pub public_key: String, // base64
    }

    #[derive(Serialize, Deserialize)]
    pub struct OutboundPickle {
        pub chain_key: String,
        pub signing_key: String,
    }

    #[derive(Serialize, Deserialize)]
    pub struct InboundPickle {
        pub chain_key: String,
        pub verifying_key: String,
    }

    impl OutboundSenderKey {
        pub fn new() -> Self {
            let mut chain_key = [0u8; 32];
            OsRng.fill_bytes(&mut chain_key);
            let signing_key = SigningKey::generate(&mut OsRng);
            Self { chain_key, signing_key }
        }

        pub fn ratchet(&mut self) -> [u8; 32] {
            // Derive message key
            let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.chain_key).unwrap();
            mac.update(&[0x01]);
            let message_key: [u8; 32] = mac.finalize().into_bytes().into();

            // Advance chain key
            let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.chain_key).unwrap();
            mac.update(&[0x02]);
            self.chain_key = mac.finalize().into_bytes().into();

            message_key
        }

        pub fn get_distribution_message(&self) -> SenderKeyDistributionMessage {
            SenderKeyDistributionMessage {
                chain_key: STANDARD.encode(&self.chain_key),
                public_key: STANDARD.encode(self.signing_key.verifying_key().to_bytes()),
            }
        }

        pub fn encrypt(&mut self, plaintext: &str) -> anyhow::Result<(String, String)> {
            let msg_key = self.ratchet();
            
            let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&msg_key));
            let nonce = Nonce::from_slice(&[0u8; 12]);
            let ciphertext = cipher.encrypt(&nonce, plaintext.as_bytes())
                .map_err(|_| anyhow::anyhow!("Encryption failed"))?;
                
            let signature = self.signing_key.sign(&ciphertext);
            
            Ok((STANDARD.encode(ciphertext), STANDARD.encode(signature.to_bytes())))
        }

        pub fn to_pickle(&self) -> String {
            let p = OutboundPickle {
                chain_key: STANDARD.encode(&self.chain_key),
                signing_key: STANDARD.encode(self.signing_key.to_bytes()),
            };
            serde_json::to_string(&p).unwrap()
        }

        pub fn from_pickle(json: &str) -> anyhow::Result<Self> {
            let p: OutboundPickle = serde_json::from_str(json)?;
            
            let mut chain_key = [0u8; 32];
            let ck_bytes = STANDARD.decode(&p.chain_key)?;
            if ck_bytes.len() != 32 { anyhow::bail!("Invalid chain key") }
            chain_key.copy_from_slice(&ck_bytes);
            
            let sk_bytes = STANDARD.decode(&p.signing_key)?;
            let signing_key = SigningKey::from_bytes(sk_bytes.as_slice().try_into()?);
            
            Ok(Self { chain_key, signing_key })
        }
    }

    impl InboundSenderKey {
        pub fn from_distribution_message(msg: &SenderKeyDistributionMessage) -> anyhow::Result<Self> {
            let mut chain_key = [0u8; 32];
            let ck_bytes = STANDARD.decode(&msg.chain_key)?;
            if ck_bytes.len() != 32 { anyhow::bail!("Invalid chain key") }
            chain_key.copy_from_slice(&ck_bytes);
            
            let pk_bytes = STANDARD.decode(&msg.public_key)?;
            let verifying_key = VerifyingKey::from_bytes(pk_bytes.as_slice().try_into()?)?;
            
            Ok(Self { chain_key, verifying_key })
        }

        pub fn ratchet(&mut self) -> [u8; 32] {
            let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.chain_key).unwrap();
            mac.update(&[0x01]);
            let message_key: [u8; 32] = mac.finalize().into_bytes().into();

            let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.chain_key).unwrap();
            mac.update(&[0x02]);
            self.chain_key = mac.finalize().into_bytes().into();

            message_key
        }

        pub fn decrypt(&mut self, ciphertext_b64: &str, signature_b64: &str) -> anyhow::Result<String> {
            let ciphertext = STANDARD.decode(ciphertext_b64)?;
            let signature_bytes = STANDARD.decode(signature_b64)?;
            
            let signature = Signature::from_bytes(signature_bytes.as_slice().try_into()?);
            
            self.verifying_key.verify_strict(&ciphertext, &signature)?;
            
            let msg_key = self.ratchet();
            
            let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&msg_key));
            let nonce = Nonce::from_slice(&[0u8; 12]);
            let plaintext_bytes = cipher.decrypt(&nonce, ciphertext.as_ref())
                .map_err(|_| anyhow::anyhow!("Decryption failed"))?;
                
            Ok(String::from_utf8(plaintext_bytes)?)
        }

        pub fn to_pickle(&self) -> String {
            let p = InboundPickle {
                chain_key: STANDARD.encode(&self.chain_key),
                verifying_key: STANDARD.encode(self.verifying_key.to_bytes()),
            };
            serde_json::to_string(&p).unwrap()
        }

        pub fn from_pickle(json: &str) -> anyhow::Result<Self> {
            let p: InboundPickle = serde_json::from_str(json)?;
            
            let mut chain_key = [0u8; 32];
            let ck_bytes = STANDARD.decode(&p.chain_key)?;
            if ck_bytes.len() != 32 { anyhow::bail!("Invalid chain key") }
            chain_key.copy_from_slice(&ck_bytes);
            
            let pk_bytes = STANDARD.decode(&p.verifying_key)?;
            let verifying_key = VerifyingKey::from_bytes(pk_bytes.as_slice().try_into()?)?;
            
            Ok(Self { chain_key, verifying_key })
        }
    }
}
