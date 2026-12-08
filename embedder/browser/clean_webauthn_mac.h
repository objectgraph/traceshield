#ifndef CLEAN_ENGINE_BROWSER_CLEAN_WEBAUTHN_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_WEBAUTHN_MAC_H_

#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "content/public/browser/authenticator_request_client_delegate.h"
#include "content/public/browser/global_routing_id.h"
#include "content/public/browser/web_authentication_delegate.h"
#include "device/fido/cable/v2_constants.h"
#include "device/fido/fido_request_handler_base.h"

#ifdef __OBJC__
@class CleanPasskeySheetController;
#else
class CleanPasskeySheetController;
#endif

namespace network::mojom {
class NetworkContext;
}

namespace clean_engine {

class CleanWebAuthenticationDelegate
    : public content::WebAuthenticationDelegate {
 public:
  CleanWebAuthenticationDelegate();
  CleanWebAuthenticationDelegate(const CleanWebAuthenticationDelegate&) =
      delete;
  CleanWebAuthenticationDelegate& operator=(
      const CleanWebAuthenticationDelegate&) = delete;
  ~CleanWebAuthenticationDelegate() override;

  // content::WebAuthenticationDelegate:
  bool SupportsResidentKeys(
      content::RenderFrameHost* render_frame_host) override;
  bool IsFocused(content::WebContents* web_contents) override;
  std::optional<TouchIdAuthenticatorConfig> GetTouchIdAuthenticatorConfig(
      content::BrowserContext* browser_context) override;
};

class CleanAuthenticatorRequestDelegate
    : public content::AuthenticatorRequestClientDelegate {
 public:
  explicit CleanAuthenticatorRequestDelegate(
      content::RenderFrameHost* render_frame_host);
  CleanAuthenticatorRequestDelegate(const CleanAuthenticatorRequestDelegate&) =
      delete;
  CleanAuthenticatorRequestDelegate& operator=(
      const CleanAuthenticatorRequestDelegate&) = delete;
  ~CleanAuthenticatorRequestDelegate() override;

  // Called by the Objective-C sheet controller on user actions.
  void OnUserCancelled();
  void OnUserRequestedBluetoothPowerOn();
  void OnUserSelectedPlatformAuthenticator();
  void OnUserSubmittedPIN(const std::u16string& pin);
  void OnUserSelectedAccount(size_t index);

  // content::AuthenticatorRequestClientDelegate:
  void SetRelyingPartyId(const std::string& rp_id) override;
  void SetUIPresentation(UIPresentation ui_presentation) override;
  void OnTransactionSuccessful(
      RequestSource request_source,
      device::FidoRequestType request_type,
      device::AuthenticatorType authenticator_type) override;
  void OnTransactionFailed(
      std::optional<device::AuthenticatorType> authenticator_type,
      InterestingFailureReason reason) override;
  void RegisterActionCallbacks(
      base::OnceClosure cancel_callback,
      base::OnceClosure immediate_not_found_callback,
      base::RepeatingClosure start_over_callback,
      AccountPreselectedCallback account_preselected_callback,
      PasswordSelectedCallback password_selected_callback,
      device::FidoRequestHandlerBase::RequestCallback request_callback,
      base::OnceClosure cancel_ui_timeout_callback,
      base::RepeatingClosure bluetooth_adapter_power_on_callback,
      base::RepeatingCallback<
          void(device::FidoRequestHandlerBase::BlePermissionCallback)>
          request_ble_permission_callback) override;
  void ConfigureDiscoveries(
      const url::Origin& origin,
      const std::string& rp_id,
      RequestSource request_source,
      device::FidoRequestType request_type,
      std::optional<device::ResidentKeyRequirement> resident_key_requirement,
      device::UserVerificationRequirement user_verification_requirement,
      bool cmtg_key_requested,
      std::optional<std::string_view> user_name,
      bool is_enclave_authenticator_available,
      device::FidoDiscoveryFactory* fido_discovery_factory) override;
  void SelectAccount(
      std::vector<device::AuthenticatorGetAssertionResponse> responses,
      base::OnceCallback<void(device::AuthenticatorGetAssertionResponse)>
          callback) override;

  // device::FidoRequestHandlerBase::Observer:
  void StartObserving(device::FidoRequestHandlerBase* request_handler) override;
  void StopObserving(device::FidoRequestHandlerBase* request_handler) override;
  void OnTransportAvailabilityEnumerated(
      device::FidoRequestHandlerBase::TransportAvailabilityInfo data) override;
  bool EmbedderControlsAuthenticatorDispatch(
      const device::FidoAuthenticator& authenticator) override;
  void BluetoothAdapterStatusChanged(
      device::FidoRequestHandlerBase::BleStatus ble_status) override;
  void FidoAuthenticatorAdded(
      const device::FidoAuthenticator& authenticator) override;
  void FidoAuthenticatorRemoved(std::string_view device_id) override;
  bool SupportsPIN() const override;
  void CollectPIN(
      CollectPINOptions options,
      base::OnceCallback<void(std::u16string)> provide_pin_cb) override;
  void FinishCollectToken() override;

 private:
  content::RenderFrameHost* GetRenderFrameHost() const;
  void OnCableEvent(device::cablev2::Event event);
  void OnBleStatusKnown(device::FidoRequestHandlerBase::BleStatus ble_status);
  void UpdateBleStatusUI(device::FidoRequestHandlerBase::BleStatus ble_status);
  void ShowSheetIfNeeded();
  void DismissSheet();

  const content::GlobalRenderFrameHostId render_frame_host_id_;
  std::string rp_id_;
  UIPresentation ui_presentation_ = UIPresentation::kModal;
  device::FidoRequestType request_type_ = device::FidoRequestType::kGetAssertion;
  std::string qr_url_;
  bool can_power_on_ble_adapter_ = false;
  device::FidoRequestHandlerBase::BleStatus ble_status_ =
      device::FidoRequestHandlerBase::BleStatus::kOff;

  std::optional<std::string> platform_authenticator_id_;
  std::string platform_authenticator_label_;

  base::OnceClosure cancel_callback_;
  base::OnceClosure immediate_not_found_callback_;
  device::FidoRequestHandlerBase::RequestCallback request_callback_;
  base::RepeatingClosure bluetooth_adapter_power_on_callback_;
  base::RepeatingCallback<
      void(device::FidoRequestHandlerBase::BlePermissionCallback)>
      request_ble_permission_callback_;

  base::OnceCallback<void(std::u16string)> provide_pin_cb_;
  std::vector<device::AuthenticatorGetAssertionResponse>
      pending_account_responses_;
  base::OnceCallback<void(device::AuthenticatorGetAssertionResponse)>
      select_account_cb_;

  base::ScopedObservation<device::FidoRequestHandlerBase,
                          device::FidoRequestHandlerBase::Observer>
      request_handler_observation_{this};

  CleanPasskeySheetController* __strong sheet_controller_ = nil;

  base::WeakPtrFactory<CleanAuthenticatorRequestDelegate> weak_factory_{this};
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_WEBAUTHN_MAC_H_
