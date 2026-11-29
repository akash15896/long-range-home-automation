//! Accepts Login with Amazon access tokens as Bearer tokens. The Alexa skill's Lambda passes on
//! the token Alexa got through account linking, so voice commands run as that Amazon account.
//!
//! A token is accepted only if Amazon's tokeninfo says it is valid and was issued to one of our
//! Login with Amazon client IDs (AMAZON_CLIENT_ID). The email then comes from Amazon's profile
//! API and goes through the normal allowlist. Checked tokens are cached (by SHA-256, never in
//! clear) until they expire, at most an hour, so Amazon is not called on every command.

use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

use serde::Deserialize;
use sha2::{Digest, Sha256};
use tokio::sync::Mutex;

const TOKENINFO_URL: &str = "https://api.amazon.com/auth/o2/tokeninfo";
const PROFILE_URL: &str = "https://api.amazon.com/user/profile";
const MAX_CACHE_AGE: Duration = Duration::from_secs(3600);
const MAX_CACHE_ENTRIES: usize = 1000;

/// Login with Amazon access tokens start with "Atza|"; ours never do.
pub fn looks_like_amazon(token: &str) -> bool {
    token.starts_with("Atza|")
}

/// The Amazon account behind a token.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AmazonIdentity {
    /// Amazon's stable account id (amzn1.account....).
    pub subject: String,
    pub email: String,
    pub name: Option<String>,
}

/// Why a token was not accepted.
#[derive(Debug, PartialEq, Eq)]
pub enum AmazonError {
    /// The token is bad, expired or meant for another app.
    Rejected(String),
    /// Amazon could not be asked.
    Unreachable(String),
}

#[derive(Deserialize)]
pub struct TokenInfo {
    aud: Option<String>,
    user_id: Option<String>,
    /// Seconds the token is still valid.
    exp: Option<u64>,
}

#[derive(Deserialize)]
struct Profile {
    user_id: Option<String>,
    email: Option<String>,
    name: Option<String>,
}

/// Checks tokeninfo's answer; returns the account id and how long the token stays valid.
pub fn check_token_info(info: &TokenInfo, client_ids: &[String]) -> Result<(String, Duration), AmazonError> {
    let aud = info.aud.as_deref().unwrap_or("");
    if !client_ids.iter().any(|id| id == aud) {
        return Err(AmazonError::Rejected("the Amazon token was issued to another app".into()));
    }
    let subject = info.user_id.clone().filter(|s| !s.is_empty()).ok_or_else(|| AmazonError::Rejected("the Amazon token has no account".into()))?;
    let left = Duration::from_secs(info.exp.unwrap_or(0));
    if left.is_zero() {
        return Err(AmazonError::Rejected("the Amazon token has expired".into()));
    }
    Ok((subject, left.min(MAX_CACHE_AGE)))
}

fn key(token: &str) -> String {
    Sha256::digest(token.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

/// Tokens already checked with Amazon, by their hash.
#[derive(Default)]
pub struct TokenCache {
    entries: Mutex<HashMap<String, (Instant, AmazonIdentity)>>,
}

impl TokenCache {
    pub async fn get(&self, token: &str) -> Option<AmazonIdentity> {
        let entries = self.entries.lock().await;
        entries.get(&key(token)).filter(|(until, _)| Instant::now() < *until).map(|(_, id)| id.clone())
    }

    pub async fn put(&self, token: &str, id: AmazonIdentity, valid_for: Duration) {
        let mut entries = self.entries.lock().await;
        let now = Instant::now();
        if entries.len() >= MAX_CACHE_ENTRIES {
            entries.retain(|_, (until, _)| now < *until);
            if entries.len() >= MAX_CACHE_ENTRIES {
                entries.clear();
            }
        }
        entries.insert(key(token), (now + valid_for, id));
    }
}

/// Asks Amazon who the token belongs to (or answers from the cache).
pub async fn verify(http: &reqwest::Client, cache: &TokenCache, token: &str, client_ids: &[String]) -> Result<AmazonIdentity, AmazonError> {
    if let Some(id) = cache.get(token).await {
        return Ok(id);
    }
    let unreachable = |e: reqwest::Error| AmazonError::Unreachable(format!("Amazon is unreachable: {e}"));

    let resp = http.get(TOKENINFO_URL).query(&[("access_token", token)]).send().await.map_err(unreachable)?;
    if resp.status().is_client_error() {
        return Err(AmazonError::Rejected("the Amazon token is invalid or expired".into()));
    }
    let info: TokenInfo = resp.error_for_status().map_err(unreachable)?.json().await.map_err(unreachable)?;
    let (subject, valid_for) = check_token_info(&info, client_ids)?;

    let resp = http.get(PROFILE_URL).bearer_auth(token).send().await.map_err(unreachable)?;
    if resp.status().is_client_error() {
        return Err(AmazonError::Rejected("Amazon refused the profile request; link the skill again".into()));
    }
    let profile: Profile = resp.error_for_status().map_err(unreachable)?.json().await.map_err(unreachable)?;
    if profile.user_id.as_deref() != Some(subject.as_str()) {
        return Err(AmazonError::Rejected("the Amazon profile does not match the token".into()));
    }
    let email = profile
        .email
        .filter(|e| e.contains('@'))
        .ok_or_else(|| AmazonError::Rejected("the Amazon account did not share an email address (scope \"profile\" missing?)".into()))?;

    let id = AmazonIdentity { subject, email: email.to_lowercase(), name: profile.name };
    cache.put(token, id.clone(), valid_for).await;
    Ok(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info(aud: &str, user: &str, exp: u64) -> TokenInfo {
        TokenInfo { aud: Some(aud.into()), user_id: Some(user.into()), exp: Some(exp) }
    }

    #[test]
    fn only_amazon_tokens_are_recognised() {
        assert!(looks_like_amazon("Atza|IwEBIabc"));
        assert!(!looks_like_amazon("acc_abc"));
        assert!(!looks_like_amazon(""));
    }

    #[test]
    fn token_must_belong_to_our_client() {
        let ours = vec!["amzn1.application-oa2-client.ours".to_string()];
        let (subject, ttl) = check_token_info(&info("amzn1.application-oa2-client.ours", "amzn1.account.A", 3597), &ours).unwrap();
        assert_eq!(subject, "amzn1.account.A");
        assert_eq!(ttl, Duration::from_secs(3597));
        assert!(check_token_info(&info("amzn1.application-oa2-client.other", "amzn1.account.A", 3597), &ours).is_err());
        assert!(check_token_info(&info("amzn1.application-oa2-client.ours", "", 3597), &ours).is_err());
        assert!(check_token_info(&info("amzn1.application-oa2-client.ours", "amzn1.account.A", 0), &ours).is_err());
        assert!(check_token_info(&info("", "amzn1.account.A", 3597), &[]).is_err());
    }

    #[test]
    fn cache_time_is_capped_at_an_hour() {
        let ours = vec!["c".to_string()];
        let (_, ttl) = check_token_info(&info("c", "u", 999_999), &ours).unwrap();
        assert_eq!(ttl, MAX_CACHE_AGE);
    }

    #[tokio::test]
    async fn cache_returns_until_expiry() {
        let cache = TokenCache::default();
        let id = AmazonIdentity { subject: "u".into(), email: "me@example.com".into(), name: None };
        cache.put("Atza|one", id.clone(), Duration::from_secs(60)).await;
        assert_eq!(cache.get("Atza|one").await, Some(id.clone()));
        assert_eq!(cache.get("Atza|two").await, None);
        cache.put("Atza|old", id, Duration::ZERO).await;
        assert_eq!(cache.get("Atza|old").await, None);
    }
}
