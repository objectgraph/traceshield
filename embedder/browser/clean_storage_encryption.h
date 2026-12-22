#ifndef CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_ENCRYPTION_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_ENCRYPTION_H_

#include <stdint.h>

#include <memory>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "mojo/public/cpp/bindings/pending_remote.h"
#include "mojo/public/cpp/bindings/receiver_set.h"
#include "services/network/public/mojom/cache_encryption_provider.mojom.h"
#include "services/network/public/mojom/cookie_encryption_provider.mojom.h"

namespace os_crypt_async {
class Encryptor;
class OSCryptAsync;
}  // namespace os_crypt_async

namespace clean_engine {

// Manages macOS Keychain-backed AES-256-GCM encryption for TraceShield's
// persistent on-disk storage:
//   1. Cookie database encryption (`CookieEncryptionProvider`)
//   2. HTTP disk cache encryption (`CacheEncryptionProvider`)
//
// The 256-bit master key is generated once using CSPRNG and stored in the
// user's macOS Login Keychain (`com.traceshield.storage.v1` / `MasterKey`).
// Pass `--ephemeral-encryption-key` in automated audits to use an in-memory
// random 256-bit key without touching the user's Keychain.
class CleanStorageEncryption
    : public network::mojom::CookieEncryptionProvider,
      public network::mojom::CacheEncryptionProvider {
 public:
  explicit CleanStorageEncryption(const base::FilePath& profile_dir);
  CleanStorageEncryption(const CleanStorageEncryption&) = delete;
  CleanStorageEncryption& operator=(const CleanStorageEncryption&) = delete;
  ~CleanStorageEncryption() override;

  enum class Status {
    kPending,
    kKeychainActive,
    kEphemeralActive,
    kKeychainUnavailable,
  };
  static Status CurrentStatus();

  mojo::PendingRemote<network::mojom::CookieEncryptionProvider>
  BindCookieEncryptionProvider();

  mojo::PendingRemote<network::mojom::CacheEncryptionProvider>
  BindCacheEncryptionProvider();

  // Atomically migrates any legacy pre-160 plaintext cookie rows (`value != ''`
  // with empty `encrypted_value`) in-place to Chromium v24 `ts1` AES-256-GCM
  // (`SHA256(host_key) + value`) and runs `VACUUM` so no plaintext remains on
  // disk. Must be called before the Network Service opens the Cookies DB.
  void MigrateLegacyPlaintextCookies(const base::FilePath& base_path);

  // network::mojom::CookieEncryptionProvider:
  void GetEncryptor(GetEncryptorCallback callback) override;

  // network::mojom::CacheEncryptionProvider:
  void GetEncryptedCacheEncryptionKey(
      GetEncryptedCacheEncryptionKeyCallback callback) override;

 private:
  void OnEncryptorReadyForCookies(
      GetEncryptorCallback callback,
      scoped_refptr<os_crypt_async::Encryptor> encryptor);

  void OnEncryptorReadyForCache(
      GetEncryptedCacheEncryptionKeyCallback callback,
      scoped_refptr<os_crypt_async::Encryptor> encryptor);

  base::FilePath cache_key_path_;
  std::unique_ptr<os_crypt_async::OSCryptAsync> os_crypt_async_;
  std::vector<uint8_t> encrypted_cache_key_;
  bool cache_key_loaded_from_disk_ = false;

  mojo::ReceiverSet<network::mojom::CookieEncryptionProvider> cookie_receivers_;
  mojo::ReceiverSet<network::mojom::CacheEncryptionProvider> cache_receivers_;
  base::WeakPtrFactory<CleanStorageEncryption> weak_factory_{this};
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_ENCRYPTION_H_
