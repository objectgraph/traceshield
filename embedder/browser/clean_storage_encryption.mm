#include "traceshield/browser/clean_storage_encryption.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <atomic>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/check.h"
#include "base/command_line.h"
#include "base/containers/span.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/strings/strcat.h"
#include "base/types/expected.h"
#include "components/os_crypt/async/browser/key_provider.h"
#include "components/os_crypt/async/browser/os_crypt_async.h"
#include "components/os_crypt/async/common/algorithm.mojom.h"
#include "components/os_crypt/async/common/encryptor.h"
#include "crypto/random.h"
#include "crypto/sha2.h"
#include "sql/database.h"
#include "sql/statement.h"
#include "sql/transaction.h"

namespace clean_engine {

namespace {

constexpr char kKeyProviderTag[] = "ts1";
constexpr size_t kAes256KeySize =
    os_crypt_async::Encryptor::Key::kAES256GCMKeySize;

NSString* const kKeychainService = @"com.traceshield.storage.v1";
NSString* const kKeychainAccount = @"MasterKey";
NSString* const kKeychainLabel = @"TraceShield Safe Storage";

base::expected<std::vector<uint8_t>, os_crypt_async::KeyProvider::KeyError>
LoadOrCreateMacKeychainKey() {
  @autoreleasepool {
    NSDictionary* query = @{
      (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
      (__bridge id)kSecAttrService : kKeychainService,
      (__bridge id)kSecAttrAccount : kKeychainAccount,
      (__bridge id)kSecReturnData : @YES,
      (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne,
    };

    auto lookup_existing = [&]()
        -> base::expected<std::vector<uint8_t>,
                          os_crypt_async::KeyProvider::KeyError> {
      CFTypeRef result = nullptr;
      OSStatus status =
          SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
      if (status == errSecSuccess && result != nullptr) {
        NSData* data = (__bridge_transfer NSData*)result;
        if (data.length == kAes256KeySize) {
          std::vector<uint8_t> out(kAes256KeySize);
          [data getBytes:out.data() length:kAes256KeySize];
          return out;
        }
        LOG(ERROR) << "TraceShield Keychain master key had unexpected size ("
                   << data.length << "); refusing to overwrite.";
        return base::unexpected(
            os_crypt_async::KeyProvider::KeyError::kTemporarilyUnavailable);
      }
      if (status == errSecItemNotFound) {
        return std::vector<uint8_t>{};
      }
      LOG(WARNING) << "TraceShield Keychain lookup failed (OSStatus=" << status
                   << "); reporting key temporarily unavailable.";
      return base::unexpected(
          os_crypt_async::KeyProvider::KeyError::kTemporarilyUnavailable);
    };

    auto existing = lookup_existing();
    if (!existing.has_value()) {
      return existing;
    }
    if (!existing->empty()) {
      return existing;
    }

    std::vector<uint8_t> new_key = crypto::RandBytesAsVector(kAes256KeySize);
    NSData* key_data = [NSData dataWithBytes:new_key.data()
                                      length:new_key.size()];
    NSDictionary* add_attrs = @{
      (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
      (__bridge id)kSecAttrService : kKeychainService,
      (__bridge id)kSecAttrAccount : kKeychainAccount,
      (__bridge id)kSecAttrLabel : kKeychainLabel,
      (__bridge id)kSecAttrAccessible :
          (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
      (__bridge id)kSecValueData : key_data,
    };
    OSStatus add_status =
        SecItemAdd((__bridge CFDictionaryRef)add_attrs, nullptr);
    if (add_status == errSecDuplicateItem) {
      // Another instance created the master key concurrently; re-read it.
      auto retry = lookup_existing();
      if (retry.has_value() && !retry->empty()) {
        return retry;
      }
      return base::unexpected(
          os_crypt_async::KeyProvider::KeyError::kTemporarilyUnavailable);
    }
    if (add_status != errSecSuccess) {
      LOG(WARNING) << "TraceShield Keychain store failed (OSStatus="
                   << add_status << "); reporting key temporarily unavailable.";
      return base::unexpected(
          os_crypt_async::KeyProvider::KeyError::kTemporarilyUnavailable);
    }

    LOG(INFO) << "TraceShield created new AES-256-GCM master key in macOS "
                 "Keychain.";
    return new_key;
  }
}

std::atomic<int> g_encryption_status{
    static_cast<int>(clean_engine::CleanStorageEncryption::Status::kPending)};

class CleanKeychainKeyProvider final : public os_crypt_async::KeyProvider {
 public:
  explicit CleanKeychainKeyProvider(bool use_ephemeral)
      : use_ephemeral_(use_ephemeral) {}
  ~CleanKeychainKeyProvider() override = default;

  void GetKey(KeyCallback callback) override {
    if (use_ephemeral_) {
      std::vector<uint8_t> key_bytes =
          crypto::RandBytesAsVector(kAes256KeySize);
      g_encryption_status.store(
          static_cast<int>(
              clean_engine::CleanStorageEncryption::Status::kEphemeralActive),
          std::memory_order_relaxed);
      LOG(INFO) << "TraceShield storage encryption active (AES-256-GCM, "
                   "ephemeral key)";
      os_crypt_async::Encryptor::Key key(
          key_bytes, os_crypt_async::mojom::Algorithm::kAES256GCM);
      std::move(callback).Run(kKeyProviderTag, std::move(key));
      return;
    }

    auto stored = LoadOrCreateMacKeychainKey();
    if (!stored.has_value()) {
      g_encryption_status.store(
          static_cast<int>(clean_engine::CleanStorageEncryption::Status::
                               kKeychainUnavailable),
          std::memory_order_relaxed);
      std::move(callback).Run(kKeyProviderTag,
                              base::unexpected(stored.error()));
      return;
    }

    g_encryption_status.store(
        static_cast<int>(
            clean_engine::CleanStorageEncryption::Status::kKeychainActive),
        std::memory_order_relaxed);
    LOG(INFO) << "TraceShield storage encryption active (AES-256-GCM, "
                 "macOS Keychain)";
    os_crypt_async::Encryptor::Key key(
        *stored, os_crypt_async::mojom::Algorithm::kAES256GCM);
    std::move(callback).Run(kKeyProviderTag, std::move(key));
  }

  bool UseForEncryption() override { return true; }

 private:
  bool use_ephemeral_ = false;
};

}  // namespace

CleanStorageEncryption::CleanStorageEncryption(
    const base::FilePath& profile_dir)
    : cache_key_path_(profile_dir.Append("Network").Append("cache_key.enc")) {
  const bool ephemeral = base::CommandLine::ForCurrentProcess()->HasSwitch(
      "ephemeral-encryption-key");
  std::vector<std::pair<os_crypt_async::OSCryptAsync::Precedence,
                        std::unique_ptr<os_crypt_async::KeyProvider>>>
      providers;
  providers.emplace_back(
      10u, std::make_unique<CleanKeychainKeyProvider>(ephemeral));
  os_crypt_async_ =
      std::make_unique<os_crypt_async::OSCryptAsync>(std::move(providers));
}

CleanStorageEncryption::~CleanStorageEncryption() = default;

// static
CleanStorageEncryption::Status CleanStorageEncryption::CurrentStatus() {
  return static_cast<Status>(
      g_encryption_status.load(std::memory_order_relaxed));
}

mojo::PendingRemote<network::mojom::CookieEncryptionProvider>
CleanStorageEncryption::BindCookieEncryptionProvider() {
  mojo::PendingRemote<network::mojom::CookieEncryptionProvider> remote;
  cookie_receivers_.Add(this, remote.InitWithNewPipeAndPassReceiver());
  return remote;
}

mojo::PendingRemote<network::mojom::CacheEncryptionProvider>
CleanStorageEncryption::BindCacheEncryptionProvider() {
  mojo::PendingRemote<network::mojom::CacheEncryptionProvider> remote;
  cache_receivers_.Add(this, remote.InitWithNewPipeAndPassReceiver());
  return remote;
}

void CleanStorageEncryption::GetEncryptor(GetEncryptorCallback callback) {
  os_crypt_async_->GetInstance(
      base::BindOnce(&CleanStorageEncryption::OnEncryptorReadyForCookies,
                     weak_factory_.GetWeakPtr(), std::move(callback)));
}

void CleanStorageEncryption::OnEncryptorReadyForCookies(
    GetEncryptorCallback callback,
    scoped_refptr<os_crypt_async::Encryptor> encryptor) {
  std::move(callback).Run(std::move(encryptor));
}

void CleanStorageEncryption::GetEncryptedCacheEncryptionKey(
    GetEncryptedCacheEncryptionKeyCallback callback) {
  os_crypt_async_->GetInstance(
      base::BindOnce(&CleanStorageEncryption::OnEncryptorReadyForCache,
                     weak_factory_.GetWeakPtr(), std::move(callback)));
}

void CleanStorageEncryption::OnEncryptorReadyForCache(
    GetEncryptedCacheEncryptionKeyCallback callback,
    scoped_refptr<os_crypt_async::Encryptor> encryptor) {
  if (!encryptor || !encryptor->IsEncryptionAvailable()) {
    LOG(WARNING) << "HTTP cache encryption key unavailable (Keychain locked or "
                    "unavailable); preserving existing cache_key.enc.";
    std::move(callback).Run({}, std::move(encryptor));
    return;
  }

  if (!cache_key_loaded_from_disk_) {
    cache_key_loaded_from_disk_ = true;
    std::string raw;
    if (base::ReadFileToString(cache_key_path_, &raw) && !raw.empty()) {
      encrypted_cache_key_.assign(raw.begin(), raw.end());
    }
  }

  bool needs_new_key = true;
  if (!encrypted_cache_key_.empty()) {
    os_crypt_async::Encryptor::DecryptFlags flags;
    std::optional<std::string> decrypted =
        encryptor->DecryptData(encrypted_cache_key_, &flags);
    if (decrypted.has_value() && decrypted->size() == kAes256KeySize) {
      needs_new_key = false;
      if (flags.should_reencrypt) {
        if (auto reencrypted = encryptor->EncryptString(*decrypted)) {
          encrypted_cache_key_ = std::move(*reencrypted);
          base::CreateDirectory(cache_key_path_.DirName());
          base::WriteFile(cache_key_path_, encrypted_cache_key_);
        }
      }
    } else if (flags.temporarily_unavailable) {
      LOG(WARNING) << "Existing encrypted cache key temporarily unavailable; "
                      "preserving cache_key.enc.";
      std::move(callback).Run({}, std::move(encryptor));
      return;
    } else {
      LOG(WARNING) << "Existing encrypted cache key could not be decrypted; "
                      "generating a fresh cache key.";
      encrypted_cache_key_.clear();
    }
  }

  if (needs_new_key) {
    std::vector<uint8_t> raw_key = crypto::RandBytesAsVector(kAes256KeySize);
    std::optional<std::vector<uint8_t>> wrapped = encryptor->EncryptString(
        std::string(raw_key.begin(), raw_key.end()));
    if (wrapped.has_value()) {
      encrypted_cache_key_ = std::move(*wrapped);
      base::CreateDirectory(cache_key_path_.DirName());
      base::WriteFile(cache_key_path_, encrypted_cache_key_);
    } else {
      LOG(ERROR) << "Failed to wrap new HTTP cache encryption key.";
      encrypted_cache_key_.clear();
    }
  }

  std::move(callback).Run(encrypted_cache_key_, std::move(encryptor));
}

void CleanStorageEncryption::MigrateLegacyPlaintextCookies(
    const base::FilePath& base_path) {
  // Obtain the encryptor synchronously (CleanKeychainKeyProvider runs inline).
  scoped_refptr<os_crypt_async::Encryptor> encryptor;
  bool callback_invoked = false;
  os_crypt_async_->GetInstance(base::BindOnce(
      [](scoped_refptr<os_crypt_async::Encryptor>* out, bool* invoked,
         scoped_refptr<os_crypt_async::Encryptor> inst) {
        *out = std::move(inst);
        *invoked = true;
      },
      &encryptor, &callback_invoked));
  CHECK(callback_invoked)
      << "CleanKeychainKeyProvider must complete synchronously";
  if (!encryptor || !encryptor->IsEncryptionAvailable()) {
    LOG(WARNING) << "Skipping legacy cookie migration: encryptor unavailable.";
    return;
  }

  const base::FilePath candidates[] = {
      base_path.Append(FILE_PATH_LITERAL("Cookies")),
      base_path.Append(FILE_PATH_LITERAL("Network"))
          .Append(FILE_PATH_LITERAL("Cookies")),
  };

  for (const base::FilePath& db_path : candidates) {
    std::optional<int64_t> file_size = base::GetFileSize(db_path);
    if (!file_size.has_value() || *file_size <= 0) {
      continue;
    }

    sql::Database db(sql::DatabaseOptions().set_exclusive_locking(false),
                     sql::Database::Tag("Cookie"));
    if (!db.Open(db_path)) {
      LOG(WARNING) << "Could not open Cookies DB for migration: "
                   << db_path.value();
      continue;
    }
    if (!db.DoesTableExist("cookies")) {
      continue;
    }

    // Fast path: exit immediately (<0.5 ms) when no plaintext rows remain.
    sql::Statement count_stmt(db.GetUniqueStatement(
        "SELECT COUNT(*) FROM cookies "
        "WHERE value != '' AND (encrypted_value IS NULL OR "
        "length(encrypted_value) = 0)"));
    if (!count_stmt.is_valid() || !count_stmt.Step() ||
        count_stmt.ColumnInt64(0) == 0) {
      continue;
    }
    count_stmt.Clear();

    sql::Transaction tx(&db);
    if (!tx.Begin()) {
      LOG(WARNING) << "Could not begin transaction for cookie migration.";
      continue;
    }

    struct PendingRow {
      int64_t rowid;
      std::vector<uint8_t> encrypted;
    };
    std::vector<PendingRow> updates;

    {
      sql::Statement select_stmt(db.GetUniqueStatement(
          "SELECT rowid, host_key, value FROM cookies "
          "WHERE value != '' AND (encrypted_value IS NULL OR "
          "length(encrypted_value) = 0)"));
      if (!select_stmt.is_valid()) {
        continue;
      }
      while (select_stmt.Step()) {
        int64_t rowid = select_stmt.ColumnInt64(0);
        std::string host_key = select_stmt.ColumnString(1);
        std::string value = select_stmt.ColumnString(2);
        // Match Chromium v24 SQLitePersistentCookieStore format exactly:
        // AES-256-GCM(SHA256(host_key) || value).
        std::string payload =
            base::StrCat({crypto::SHA256HashString(host_key), value});
        std::optional<std::vector<uint8_t>> ciphertext =
            encryptor->EncryptString(payload);
        if (!ciphertext.has_value()) {
          LOG(WARNING) << "Failed to encrypt legacy cookie rowid=" << rowid;
          continue;
        }
        updates.push_back({rowid, std::move(*ciphertext)});
      }
    }

    if (updates.empty()) {
      continue;
    }

    sql::Statement update_stmt(db.GetUniqueStatement(
        "UPDATE cookies SET encrypted_value = ?, value = '' WHERE rowid = ?"));
    bool all_ok = update_stmt.is_valid();
    for (const PendingRow& row : updates) {
      if (!all_ok) {
        break;
      }
      update_stmt.Reset(/*clear_bound_vars=*/true);
      update_stmt.BindBlob(0, row.encrypted);
      update_stmt.BindInt64(1, row.rowid);
      if (!update_stmt.Run()) {
        all_ok = false;
      }
    }
    update_stmt.Clear();

    if (!all_ok || !tx.Commit()) {
      LOG(WARNING) << "Cookie encryption migration rolled back for "
                   << db_path.value();
      continue;
    }

    // Rewrite SQLite file to purge old plaintext bytes from freelist pages.
    if (!db.Execute("VACUUM")) {
      LOG(WARNING) << "VACUUM after cookie migration failed for "
                   << db_path.value();
    }
    LOG(INFO) << "TraceShield migrated " << updates.size()
              << " legacy plaintext cookies to AES-256-GCM (" << db_path.value()
              << ")";
  }
}

}  // namespace clean_engine
