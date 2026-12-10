#include "traceshield/browser/clean_storage_encryption.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "components/os_crypt/async/browser/key_provider.h"
#include "components/os_crypt/async/browser/os_crypt_async.h"
#include "components/os_crypt/async/common/algorithm.mojom.h"
#include "components/os_crypt/async/common/encryptor.h"
#include "crypto/random.h"

namespace clean_engine {

namespace {

constexpr char kKeyProviderTag[] = "ts1";
constexpr size_t kAes256KeySize =
    os_crypt_async::Encryptor::Key::kAES256GCMKeySize;

NSString* const kKeychainService = @"com.traceshield.storage.v1";
NSString* const kKeychainAccount = @"MasterKey";
NSString* const kKeychainLabel = @"TraceShield Safe Storage";

std::optional<std::vector<uint8_t>> LoadOrCreateMacKeychainKey() {
  @autoreleasepool {
    NSDictionary* query = @{
      (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
      (__bridge id)kSecAttrService : kKeychainService,
      (__bridge id)kSecAttrAccount : kKeychainAccount,
      (__bridge id)kSecReturnData : @YES,
      (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne,
    };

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
      LOG(WARNING) << "TraceShield Keychain master key had unexpected size ("
                   << data.length << "); regenerating.";
      NSDictionary* del_query = @{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : kKeychainService,
        (__bridge id)kSecAttrAccount : kKeychainAccount,
      };
      SecItemDelete((__bridge CFDictionaryRef)del_query);
    } else if (status != errSecItemNotFound) {
      LOG(WARNING) << "TraceShield Keychain lookup failed (OSStatus=" << status
                   << "); falling back to ephemeral session encryption key.";
      return std::nullopt;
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
    if (add_status != errSecSuccess) {
      LOG(WARNING) << "TraceShield Keychain store failed (OSStatus="
                   << add_status
                   << "); using ephemeral session encryption key.";
      return std::nullopt;
    }

    LOG(INFO) << "TraceShield created new AES-256-GCM master key in macOS "
                 "Keychain.";
    return new_key;
  }
}

class CleanKeychainKeyProvider final : public os_crypt_async::KeyProvider {
 public:
  explicit CleanKeychainKeyProvider(bool use_ephemeral)
      : use_ephemeral_(use_ephemeral) {}
  ~CleanKeychainKeyProvider() override = default;

  void GetKey(KeyCallback callback) override {
    std::vector<uint8_t> key_bytes;
    if (use_ephemeral_) {
      key_bytes = crypto::RandBytesAsVector(kAes256KeySize);
      LOG(INFO) << "TraceShield storage encryption active (AES-256-GCM, "
                   "ephemeral key)";
    } else if (auto stored = LoadOrCreateMacKeychainKey(); stored.has_value()) {
      key_bytes = std::move(*stored);
      LOG(INFO) << "TraceShield storage encryption active (AES-256-GCM, "
                   "macOS Keychain)";
    } else {
      key_bytes = crypto::RandBytesAsVector(kAes256KeySize);
    }

    os_crypt_async::Encryptor::Key key(
        key_bytes, os_crypt_async::mojom::Algorithm::kAES256GCM);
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

}  // namespace clean_engine
