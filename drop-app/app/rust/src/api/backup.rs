use aes_gcm::{
    aead::{Aead, AeadCore, KeyInit, OsRng},
    Aes256Gcm, Key, Nonce,
};
use pbkdf2::pbkdf2_hmac;
use sha2::Sha256;
use std::fs;
use std::path::Path;

fn derive_key(password: &str, salt: &[u8]) -> Key<Aes256Gcm> {
    let mut key_bytes = [0u8; 32];
    pbkdf2_hmac::<Sha256>(password.as_bytes(), salt, 100_000, &mut key_bytes);
    Key::<Aes256Gcm>::from_slice(&key_bytes).clone()
}

pub fn export_encrypted_backup(password: String, db_path: String, out_path: String) -> anyhow::Result<()> {
    let db_bytes = fs::read(&db_path)?;
    
    // Generate salt and nonce
    let mut salt_bytes = [0u8; 16];
    rand_core::RngCore::fill_bytes(&mut OsRng, &mut salt_bytes);
    
    let key = derive_key(&password, &salt_bytes);
    let cipher = Aes256Gcm::new(&key);
    let nonce = Aes256Gcm::generate_nonce(&mut OsRng); // 96-bits; unique per message
    
    let ciphertext = cipher.encrypt(&nonce, db_bytes.as_ref())
        .map_err(|_| anyhow::anyhow!("Encryption failure"))?;
    
    // Output format: [16 bytes salt] [12 bytes nonce] [ciphertext]
    let mut out_data = Vec::new();
    out_data.extend_from_slice(&salt_bytes);
    out_data.extend_from_slice(nonce.as_ref());
    out_data.extend_from_slice(&ciphertext);
    
    fs::write(&out_path, out_data)?;
    Ok(())
}

pub fn import_encrypted_backup(password: String, backup_path: String, db_path: String) -> anyhow::Result<()> {
    let backup_data = fs::read(&backup_path)?;
    
    if backup_data.len() < 16 + 12 {
        return Err(anyhow::anyhow!("Invalid backup file"));
    }
    
    let (salt, rest) = backup_data.split_at(16);
    let (nonce_bytes, ciphertext) = rest.split_at(12);
    
    let key = derive_key(&password, salt);
    let cipher = Aes256Gcm::new(&key);
    let nonce = Nonce::from_slice(nonce_bytes);
    
    let plaintext = cipher.decrypt(nonce, ciphertext)
        .map_err(|_| anyhow::anyhow!("Decryption failure or invalid password"))?;
        
    fs::write(&db_path, plaintext)?;
    Ok(())
}
