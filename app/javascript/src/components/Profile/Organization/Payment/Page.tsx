import React, { useState, useEffect, useRef } from "react";
import type { AxiosError } from "axios";
import {
  CreditCard,
  Warning as AlertCircle,
  CheckCircle as CheckCircle2,
  ArrowSquareOut as ExternalLink,
  CircleNotch as Loader2,
  Buildings as Building2,
  Shield,
  ArrowRight,
  QrCode,
  Copy,
  DeviceMobile,
  ArrowsClockwise,
} from "@phosphor-icons/react";
import {
  Card,
  CardContent,
  CardHeader,
  CardTitle,
  CardDescription,
} from "../../../ui/card";
import { Button } from "../../../ui/button";
import { Input } from "../../../ui/input";
import { Label } from "../../../ui/label";
import { Switch } from "../../../ui/switch";
import { Alert, AlertDescription, AlertTitle } from "../../../ui/alert";
import { Badge } from "../../../ui/badge";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "../../../ui/dialog";
import { paymentSettings, quickBooksApi } from "apis/api";
import RazorpayConnection from "./RazorpayConnection";
import {
  ApiStatus as PaymentSettingsStatus,
  MIRU_APP_SUPPORT_EMAIL_ID,
} from "../../../../constants/index";
import { Skeleton } from "../../../ui/skeleton";
import { i18n } from "../../../../i18n";
import { MiruLogoWithTextSVG } from "miruIcons";
import { toast } from "sonner";

const UPI_ID_PATTERN = /^[a-zA-Z0-9._-]{2,256}@[a-zA-Z][a-zA-Z0-9_-]{2,64}$/;

const PaypalIcon = ({ className }: { className?: string }) => (
  <svg
    className={`${className} text-[#003087] dark:text-[#88b4ff]`}
    fill="none"
    viewBox="0 0 24 24"
  >
    <path
      d="M7.076 21.337H2.47a.641.641 0 0 1-.633-.74L4.944.901C5.026.382 5.474 0 5.998 0h7.46c2.57 0 4.578.543 5.69 1.81.514.586.84 1.196.994 1.86.16.696.163 1.52.008 2.5l-.012.072v.638l.4.225c.34.18.61.386.815.62.34.39.56.885.65 1.472.094.605.063 1.325-.09 2.14-.177.938-.462 1.755-.846 2.424a4.8 4.8 0 0 1-1.34 1.47 5.42 5.42 0 0 1-1.805.815c-.67.174-1.435.262-2.276.262h-.542c-.387 0-.763.14-1.058.39a1.64 1.64 0 0 0-.55 1.002l-.04.22-.706 4.476-.032.164c-.008.052-.023.078-.045.096a.12.12 0 0 1-.075.026H7.076Z"
      fill="currentColor"
    />
  </svg>
);

const OrganizationPaymentSettingsPage: React.FC = () => {
  const razorpayProviderRef = useRef<HTMLDivElement | null>(null);
  const paypalProviderRef = useRef<HTMLDivElement | null>(null);
  const [status, setStatus] = useState<PaymentSettingsStatus>(
    PaymentSettingsStatus.IDLE
  );
  const [isStripeConnected, setIsStripeConnected] = useState<boolean>(false);
  const [showDisconnectDialog, setShowDisconnectDialog] =
    useState<boolean>(false);
  const [isConnecting, setIsConnecting] = useState<boolean>(false);
  const [isDisconnecting, setIsDisconnecting] = useState<boolean>(false);
  const [isSavingUpi, setIsSavingUpi] = useState<boolean>(false);
  const [isSavingRazorpay, setIsSavingRazorpay] = useState<boolean>(false);
  const [razorpayApiKeysBlocked, setRazorpayApiKeysBlocked] =
    useState<boolean>(true);
  const [isSavingPaypal, setIsSavingPaypal] = useState<boolean>(false);
  const [isDisconnectingPaypal, setIsDisconnectingPaypal] =
    useState<boolean>(false);

  const [showPaypalDisconnectDialog, setShowPaypalDisconnectDialog] =
    useState<boolean>(false);

  const [isConnectingQuickBooks, setIsConnectingQuickBooks] =
    useState<boolean>(false);

  const [isDisconnectingQuickBooks, setIsDisconnectingQuickBooks] =
    useState<boolean>(false);
  const [isSavingQuickBooks, setIsSavingQuickBooks] = useState<boolean>(false);
  const [isSyncingQuickBooks, setIsSyncingQuickBooks] =
    useState<boolean>(false);
  const [accountLink, setAccountLink] = useState<string | null>(null);
  const [stripeAccountDetails, setStripeAccountDetails] = useState<any>(null);
  const [upiSettings, setUpiSettings] = useState({
    enabled: false,
    enabledOnInvoices: true,
    upiId: "",
    payeeName: "",
    merchantCategoryCode: "",
    paymentLink: "",
    qrCodeSvg: "",
    qrCodeDataUri: "",
  });
  const canEnableUpi = upiSettings.upiId.trim().length > 0;

  const [razorpaySettings, setRazorpaySettings] = useState({
    enabled: false,
    enabledOnInvoices: true,
    keyId: "",
    keySecret: "",
    keySecretConfigured: false,
    webhookSecret: "",
    webhookSecretConfigured: false,
    linkedAccountId: "",
    platformFeePercent: "5",
    routeTransfersEnabled: false,
    payoutsEnabled: false,
    payoutAccountNumber: "",
    payrollApiId: "",
    payrollApiKey: "",
    payrollApiKeyConfigured: false,
    payoutUpiId: "",
    payoutPurpose: "payout",
    payoutQueueIfLowBalance: false,
  });

  const [paypalSettings, setPaypalSettings] = useState({
    connected: false,
    enabled: false,
    enabledOnInvoices: true,
    clientId: "",
    clientSecret: "",
    clientSecretConfigured: false,
    environment: "live",
    webhookId: "",
    webhookError: "",
    webhookUrl: "",
  });

  const [quickBooksSettings, setQuickBooksSettings] = useState({
    configured: false,
    connected: false,
    status: "",
    environment: "sandbox",
    realmId: "",
    companyName: "",
    reconnectRequired: false,
    incomeAccountId: "",
    accountsReceivableAccountId: "",
    depositAccountId: "",
    serviceItemId: "",
    taxCodeId: "",
  });

  const razorpayWebhookUrl = `${window.location.origin}/webhooks/razorpay/payment_links`;
  const razorpayPayoutWebhookUrl = `${window.location.origin}/webhooks/razorpay/payouts`;
  const razorpayPaymentWebhookEvents = [
    "payment_link.paid",
    "payment_link.partially_paid",
    "payment_link.cancelled",
    "payment_link.expired",
  ];

  const razorpayPayoutWebhookEvents = [
    "payout.pending",
    "payout.queued",
    "payout.initiated",
    "payout.processed",
    "payout.updated",
    "payout.failed",
    "payout.rejected",
    "payout.reversed",
    "payout.cancelled",
  ];

  const razorpayWebhookSetupText = [
    `${i18n.t(
      "paymentSettingsPage.razorpayPaymentWebhookUrl"
    )}: ${razorpayWebhookUrl}`,
    `${i18n.t(
      "paymentSettingsPage.razorpayPaymentWebhookEvents"
    )}: ${razorpayPaymentWebhookEvents.join(", ")}`,
    `${i18n.t(
      "paymentSettingsPage.razorpayPayoutWebhookUrl"
    )}: ${razorpayPayoutWebhookUrl}`,
    `${i18n.t(
      "paymentSettingsPage.razorpayPayoutWebhookEvents"
    )}: ${razorpayPayoutWebhookEvents.join(", ")}`,
  ].join("\n");

  const razorpayKeysReady =
    razorpaySettings.keyId.trim().length > 0 &&
    (razorpaySettings.keySecretConfigured ||
      razorpaySettings.keySecret.trim().length > 0);

  const razorpayInvoicesReady =
    razorpaySettings.enabled && razorpaySettings.enabledOnInvoices;

  const razorpayWebhookReady =
    razorpaySettings.webhookSecretConfigured ||
    razorpaySettings.webhookSecret.trim().length > 0;

  const razorpayPayoutsReady =
    !razorpaySettings.payoutsEnabled ||
    (razorpaySettings.payoutAccountNumber.trim().length > 0 &&
      razorpaySettings.payoutUpiId.trim().length > 0);

  const razorpayChecklist = [
    {
      complete: razorpayKeysReady,
      title: i18n.t("paymentSettingsPage.razorpayChecklist.keysTitle"),
      description: i18n.t(
        "paymentSettingsPage.razorpayChecklist.keysDescription"
      ),
    },
    {
      complete: razorpayInvoicesReady,
      title: i18n.t("paymentSettingsPage.razorpayChecklist.invoiceTitle"),
      description: i18n.t(
        "paymentSettingsPage.razorpayChecklist.invoiceDescription"
      ),
    },
    {
      complete: razorpayWebhookReady,
      title: i18n.t("paymentSettingsPage.razorpayChecklist.webhookTitle"),
      description: i18n.t(
        "paymentSettingsPage.razorpayChecklist.webhookDescription"
      ),
    },
    {
      complete: razorpayPayoutsReady,
      title: i18n.t("paymentSettingsPage.razorpayChecklist.payoutsTitle"),
      description: i18n.t(
        "paymentSettingsPage.razorpayChecklist.payoutsDescription"
      ),
    },
  ];

  const completedRazorpaySteps = razorpayChecklist.filter(
    step => step.complete
  ).length;
  const razorpayReadyForInvoices = razorpayKeysReady && razorpayInvoicesReady;

  const applyPaypalSettings = (paypal: any = {}) => {
    setPaypalSettings({
      connected: !!paypal.connected,
      enabled: !!paypal.enabled,
      enabledOnInvoices: paypal.enabledOnInvoices ?? true,
      clientId: paypal.clientId || "",
      clientSecret: "",
      clientSecretConfigured: !!paypal.clientSecretConfigured,
      environment: paypal.environment || "live",
      webhookId: paypal.webhookId || "",
      webhookError: paypal.webhookError || "",
      webhookUrl: paypal.webhookUrl || "",
    });
  };

  const applyQuickBooksSettings = (quickbooks: any = {}) => {
    const mappingSettings = quickbooks.mappingSettings || {};

    setQuickBooksSettings({
      configured: !!quickbooks.configured,
      connected: !!quickbooks.connected,
      status: quickbooks.status || "",
      environment: quickbooks.environment || "sandbox",
      realmId: quickbooks.realmId || "",
      companyName: quickbooks.companyName || "",
      reconnectRequired: !!quickbooks.reconnectRequired,
      incomeAccountId: mappingSettings.incomeAccountId || "",
      accountsReceivableAccountId:
        mappingSettings.accountsReceivableAccountId || "",
      depositAccountId: mappingSettings.depositAccountId || "",
      serviceItemId: mappingSettings.serviceItemId || "",
      taxCodeId: mappingSettings.taxCodeId || "",
    });
  };

  const fetchPaymentSettings = async () => {
    try {
      setStatus(PaymentSettingsStatus.LOADING);
      const res = await paymentSettings.get();
      setIsStripeConnected(res.data.providers.stripe.connected);
      if (res.data.providers.stripe.connected) {
        setStripeAccountDetails(res.data.providers.stripe.account_details);
      }
      const upi = res.data.providers.upi;
      if (upi) {
        setUpiSettings({
          enabled: !!upi.enabled,
          enabledOnInvoices: upi.enabledOnInvoices ?? true,
          upiId: upi.upiId || "",
          payeeName: upi.payeeName || "",
          merchantCategoryCode: upi.merchantCategoryCode || "",
          paymentLink: upi.paymentLink || "",
          qrCodeSvg: upi.qrCodeSvg || "",
          qrCodeDataUri: upi.qrCodeDataUri || "",
        });
      }
      const razorpay = res.data.providers.razorpay;
      if (razorpay) {
        setRazorpaySettings(settings => ({
          ...settings,
          enabled: !!razorpay.enabled,
          enabledOnInvoices: razorpay.enabledOnInvoices ?? true,
          keyId: razorpay.keyId || "",
          keySecret: "",
          keySecretConfigured: !!razorpay.keySecretConfigured,
          webhookSecret: "",
          webhookSecretConfigured: !!razorpay.webhookSecretConfigured,
          linkedAccountId: razorpay.linkedAccountId || "",
          platformFeePercent: razorpay.platformFeePercent || "5",
          routeTransfersEnabled: !!razorpay.routeTransfersEnabled,
          payoutsEnabled: !!razorpay.payoutsEnabled,
          payoutAccountNumber: razorpay.payoutAccountNumber || "",
          payrollApiId: razorpay.payrollApiId || "",
          payrollApiKey: "",
          payrollApiKeyConfigured: !!razorpay.payrollApiKeyConfigured,
          payoutUpiId: razorpay.payoutUpiId || "",
          payoutPurpose: razorpay.payoutPurpose || "payout",
          payoutQueueIfLowBalance: !!razorpay.payoutQueueIfLowBalance,
        }));
      }
      applyPaypalSettings(res.data.providers.paypal);
      applyQuickBooksSettings(res.data.providers.quickbooks);
      setStatus(PaymentSettingsStatus.SUCCESS);
    } catch (error) {
      console.error("Failed to fetch payment settings:", error);
      setStatus(PaymentSettingsStatus.ERROR);
    }
  };

  const updateUpiSetting = (key: string, value: string | boolean) => {
    setUpiSettings(settings => {
      const nextSettings = { ...settings, [key]: value };

      if (
        key === "upiId" &&
        typeof value === "string" &&
        value.trim().length === 0
      ) {
        nextSettings.enabled = false;
        nextSettings.paymentLink = "";
        nextSettings.qrCodeSvg = "";
        nextSettings.qrCodeDataUri = "";
      }

      return nextSettings;
    });
  };

  const updateRazorpaySetting = (key: string, value: string | boolean) => {
    setRazorpaySettings(settings => ({ ...settings, [key]: value }));
  };

  const updatePaypalSetting = (key: string, value: string | boolean) => {
    setPaypalSettings(settings => ({ ...settings, [key]: value }));
  };

  const updateQuickBooksSetting = (key: string, value: string) => {
    setQuickBooksSettings(settings => ({ ...settings, [key]: value }));
  };

  const saveUpiSettings = async () => {
    const upiId = upiSettings.upiId.trim();

    if (upiId.length > 0 && !UPI_ID_PATTERN.test(upiId)) {
      toast.error(i18n.t("paymentSettingsPage.invalidUpiId"));

      return;
    }

    try {
      setIsSavingUpi(true);
      const res = await paymentSettings.updateUpi({
        enabled: upiId.length > 0 && upiSettings.enabled,
        enabled_on_invoices: upiSettings.enabledOnInvoices,
        upi_id: upiId,
        payee_name: upiSettings.payeeName,
        merchant_category_code: upiSettings.merchantCategoryCode,
      });
      const upi = res.data.providers.upi;
      setUpiSettings({
        enabled: !!upi.enabled,
        enabledOnInvoices: upi.enabledOnInvoices ?? true,
        upiId: upi.upiId || "",
        payeeName: upi.payeeName || "",
        merchantCategoryCode: upi.merchantCategoryCode || "",
        paymentLink: upi.paymentLink || "",
        qrCodeSvg: upi.qrCodeSvg || "",
        qrCodeDataUri: upi.qrCodeDataUri || "",
      });
      toast.success(i18n.t("paymentSettingsPage.upiSaved"));
    } catch (error) {
      console.error("Failed to save UPI settings:", error);
      toast.error(i18n.t("paymentSettingsPage.upiSaveFailed"));
    } finally {
      setIsSavingUpi(false);
    }
  };

  const saveRazorpaySettings = async () => {
    if (
      razorpaySettings.enabled &&
      razorpaySettings.keyId.trim().length === 0
    ) {
      toast.error(i18n.t("paymentSettingsPage.razorpayKeyIdRequired"));

      return;
    }

    if (
      razorpaySettings.enabled &&
      !razorpaySettings.keySecretConfigured &&
      razorpaySettings.keySecret.trim().length === 0
    ) {
      toast.error(i18n.t("paymentSettingsPage.razorpayKeySecretRequired"));

      return;
    }

    if (
      razorpaySettings.payoutsEnabled &&
      (razorpaySettings.payoutAccountNumber.trim().length === 0 ||
        razorpaySettings.payoutUpiId.trim().length === 0)
    ) {
      toast.error(i18n.t("paymentSettingsPage.razorpayPayoutDetailsRequired"));

      return;
    }

    try {
      setIsSavingRazorpay(true);
      const res = await paymentSettings.updateRazorpay({
        enabled: razorpaySettings.enabled,
        enabled_on_invoices: razorpaySettings.enabledOnInvoices,
        key_id: razorpaySettings.keyId,
        key_secret: razorpaySettings.keySecret,
        webhook_secret: razorpaySettings.webhookSecret,
        linked_account_id: razorpaySettings.linkedAccountId,
        platform_fee_percent: razorpaySettings.platformFeePercent,
        route_transfers_enabled: razorpaySettings.routeTransfersEnabled,
        payouts_enabled: razorpaySettings.payoutsEnabled,
        payout_account_number: razorpaySettings.payoutAccountNumber,
        payroll_api_id: razorpaySettings.payrollApiId,
        payroll_api_key: razorpaySettings.payrollApiKey,
        payout_upi_id: razorpaySettings.payoutUpiId,
        payout_purpose: razorpaySettings.payoutPurpose,
        payout_queue_if_low_balance: razorpaySettings.payoutQueueIfLowBalance,
      });
      const razorpay = res.data.providers.razorpay;
      setRazorpaySettings(settings => ({
        ...settings,
        enabled: !!razorpay.enabled,
        enabledOnInvoices: razorpay.enabledOnInvoices ?? true,
        keyId: razorpay.keyId || "",
        keySecret: "",
        keySecretConfigured: !!razorpay.keySecretConfigured,
        webhookSecret: "",
        webhookSecretConfigured: !!razorpay.webhookSecretConfigured,
        linkedAccountId: razorpay.linkedAccountId || "",
        platformFeePercent: razorpay.platformFeePercent || "5",
        routeTransfersEnabled: !!razorpay.routeTransfersEnabled,
        payoutsEnabled: !!razorpay.payoutsEnabled,
        payoutAccountNumber: razorpay.payoutAccountNumber || "",
        payrollApiId: razorpay.payrollApiId || "",
        payrollApiKey: "",
        payrollApiKeyConfigured: !!razorpay.payrollApiKeyConfigured,
        payoutUpiId: razorpay.payoutUpiId || "",
        payoutPurpose: razorpay.payoutPurpose || "payout",
        payoutQueueIfLowBalance: !!razorpay.payoutQueueIfLowBalance,
      }));
      toast.success(i18n.t("paymentSettingsPage.razorpaySaved"));
    } catch (error) {
      const response = (error as AxiosError<{ code?: string; errors?: string }>)
        ?.response;
      if (response?.status === 409) {
        setRazorpayApiKeysBlocked(true);
        razorpayProviderRef.current?.scrollIntoView({ behavior: "smooth" });

        return;
      }

      if (
        response?.data?.code === "razorpay_payout_recovery_required" &&
        typeof response.data.errors === "string"
      ) {
        toast.error(response.data.errors);

        return;
      }
      console.error("Failed to save Razorpay settings:", error);
      toast.error(i18n.t("paymentSettingsPage.razorpaySaveFailed"));
    } finally {
      setIsSavingRazorpay(false);
    }
  };

  const savePaypalSettings = async () => {
    if (paypalSettings.clientId.trim().length === 0) {
      toast.error(i18n.t("paymentSettingsPage.paypalClientIdRequired"));

      return;
    }

    if (
      !paypalSettings.clientSecretConfigured &&
      paypalSettings.clientSecret.trim().length === 0
    ) {
      toast.error(i18n.t("paymentSettingsPage.paypalClientSecretRequired"));

      return;
    }

    try {
      setIsSavingPaypal(true);
      const res = await paymentSettings.updatePaypal({
        enabled: paypalSettings.enabled,
        enabled_on_invoices: paypalSettings.enabledOnInvoices,
        client_id: paypalSettings.clientId,
        client_secret: paypalSettings.clientSecret,
        environment: paypalSettings.environment,
      });
      applyPaypalSettings(res.data.providers.paypal);
      toast.success(i18n.t("paymentSettingsPage.paypalSaved"));
    } catch (error: any) {
      const reason = error?.response?.data?.errors;
      toast.error(
        typeof reason === "string" && reason.length > 0
          ? reason
          : i18n.t("paymentSettingsPage.paypalSaveFailed")
      );

      const refreshed = await paymentSettings.get().catch(() => null);

      if (refreshed) {
        applyPaypalSettings(refreshed.data.providers.paypal);
      }
    } finally {
      setIsSavingPaypal(false);
    }
  };

  const disconnectPaypal = async () => {
    try {
      setIsDisconnectingPaypal(true);
      const res = await paymentSettings.disconnectPaypal();
      applyPaypalSettings(res.data.providers.paypal);
      setShowPaypalDisconnectDialog(false);
      toast.success(i18n.t("paymentSettingsPage.paypalDisconnected"));
    } catch {
      toast.error(i18n.t("paymentSettingsPage.paypalDisconnectFailed"));
    } finally {
      setIsDisconnectingPaypal(false);
    }
  };

  const connectQuickBooks = async () => {
    try {
      setIsConnectingQuickBooks(true);
      const res = await quickBooksApi.connect();
      window.location.assign(res.data.authorizationUrl);
    } catch (error) {
      console.error("Failed to connect QuickBooks:", error);
      toast.error(i18n.t("paymentSettingsPage.quickBooksConnectFailed"));
      setIsConnectingQuickBooks(false);
    }
  };

  const disconnectQuickBooks = async () => {
    try {
      setIsDisconnectingQuickBooks(true);
      const res = await quickBooksApi.disconnect();
      applyQuickBooksSettings(res.data.quickbooks);
      toast.success(i18n.t("paymentSettingsPage.quickBooksDisconnected"));
    } catch (error) {
      console.error("Failed to disconnect QuickBooks:", error);
      toast.error(i18n.t("paymentSettingsPage.quickBooksDisconnectFailed"));
    } finally {
      setIsDisconnectingQuickBooks(false);
    }
  };

  const saveQuickBooksSettings = async () => {
    try {
      setIsSavingQuickBooks(true);
      const res = await quickBooksApi.updateSettings({
        income_account_id: quickBooksSettings.incomeAccountId,
        accounts_receivable_account_id:
          quickBooksSettings.accountsReceivableAccountId,
        deposit_account_id: quickBooksSettings.depositAccountId,
        service_item_id: quickBooksSettings.serviceItemId,
        tax_code_id: quickBooksSettings.taxCodeId,
      });
      applyQuickBooksSettings(res.data.quickbooks);
      toast.success(i18n.t("paymentSettingsPage.quickBooksSaved"));
    } catch (error) {
      console.error("Failed to save QuickBooks settings:", error);
      toast.error(i18n.t("paymentSettingsPage.quickBooksSaveFailed"));
    } finally {
      setIsSavingQuickBooks(false);
    }
  };

  const syncQuickBooksWorkspace = async () => {
    try {
      setIsSyncingQuickBooks(true);
      const res = await quickBooksApi.sync();
      const sync = res.data.quickbooks.sync;
      toast.success(
        i18n.t("paymentSettingsPage.quickBooksSyncQueued", {
          clients: sync.clientsQueued,
          invoices: sync.invoicesQueued,
          payments: sync.paymentsQueued,
        })
      );
    } catch (error) {
      console.error("Failed to sync QuickBooks workspace:", error);
      toast.error(i18n.t("paymentSettingsPage.quickBooksSyncFailed"));
    } finally {
      setIsSyncingQuickBooks(false);
    }
  };

  const copyText = async (value: string) => {
    if (!value) return;

    try {
      await navigator.clipboard.writeText(value);
      toast.success(i18n.t("paymentSettingsPage.copied"));
    } catch (error) {
      console.error("Failed to copy to clipboard:", error);
      toast.error(i18n.t("paymentSettingsPage.copyFailed"));
    }
  };

  const connectStripe = async () => {
    try {
      setIsConnecting(true);
      const res = await paymentSettings.connectStripe();
      setAccountLink(res.data.accountLink);
    } catch (error) {
      console.error("Failed to connect Stripe:", error);
      setIsConnecting(false);
    }
  };

  const disconnectStripe = async () => {
    try {
      setIsDisconnecting(true);
      await paymentSettings.disconnectStripe();
      setIsStripeConnected(false);
      setStripeAccountDetails(null);
      setShowDisconnectDialog(false);
    } catch (error) {
      console.error("Failed to disconnect Stripe:", error);
    } finally {
      setIsDisconnecting(false);
    }
  };

  useEffect(() => {
    fetchPaymentSettings();
  }, []);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const quickBooksResult = params.get("quickbooks");

    if (!quickBooksResult) return;

    if (quickBooksResult === "connected") {
      toast.success(i18n.t("paymentSettingsPage.quickBooksConnected"));
    } else if (quickBooksResult === "error") {
      toast.error(i18n.t("paymentSettingsPage.quickBooksConnectFailed"));
    }

    params.delete("quickbooks");
    const search = params.toString();
    const path = [
      window.location.pathname,
      search ? `?${search}` : "",
      window.location.hash,
    ].join("");

    window.history.replaceState({}, document.title, path);
  }, []);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);

    const provider = params.get("provider");

    if (provider === "razorpay") {
      razorpayProviderRef.current?.scrollIntoView({
        behavior: "smooth",
        block: "start",
      });
    } else if (provider === "paypal") {
      paypalProviderRef.current?.scrollIntoView({
        behavior: "smooth",
        block: "start",
      });
    }
  }, [status]);

  useEffect(() => {
    if (accountLink) {
      window.location.href = accountLink;
    }
  }, [accountLink]);

  const LoadingSkeleton = () => (
    <div className="space-y-4">
      <Skeleton className="h-4 w-1/3" />
      <Skeleton className="h-4 w-2/3" />
      <Skeleton className="h-10 w-32" />
    </div>
  );

  return (
    <div className="min-h-screen bg-muted/40">
      <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
        <div className="space-y-6">
          {/* Payment Providers Section */}
          <Card className="border-border shadow-sm">
            <CardHeader>
              <div className="flex items-center space-x-2">
                <CreditCard className="h-5 w-5 text-muted-foreground" />
                <CardTitle>{i18n.t("paymentSettingsPage.title")}</CardTitle>
              </div>
              <CardDescription>
                {i18n.t("paymentSettingsPage.description")}
              </CardDescription>
            </CardHeader>
            <CardContent>
              {status === PaymentSettingsStatus.LOADING ? (
                <LoadingSkeleton />
              ) : status === PaymentSettingsStatus.ERROR ? (
                <Alert variant="destructive">
                  <AlertCircle className="h-4 w-4" />
                  <AlertTitle>
                    {i18n.t("paymentSettingsPage.errorTitle")}
                  </AlertTitle>
                  <AlertDescription>
                    {i18n.t("paymentSettingsPage.errorDescription")}
                  </AlertDescription>
                </Alert>
              ) : (
                <div className="space-y-6">
                  {/* Stripe Provider */}
                  <div className="rounded-lg border border-border bg-card p-4 sm:p-6">
                    <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
                      <div className="flex min-w-0 flex-1 items-start gap-4">
                        <div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-lg border border-border bg-muted">
                          <svg
                            className="h-7 w-7"
                            viewBox="0 0 24 24"
                            fill="none"
                          >
                            <path
                              d="M13.976 9.15c-2.172-.806-3.356-1.426-3.356-2.409 0-.831.683-1.305 1.901-1.305 2.227 0 4.515.858 6.09 1.631l.89-5.494C18.252.975 15.697 0 12.165 0 9.667 0 7.589.654 6.104 1.872 4.56 3.147 3.757 4.992 3.757 7.218c0 4.039 2.467 5.76 6.476 7.219 2.585.92 3.445 1.574 3.445 2.583 0 .98-.84 1.545-2.354 1.545-1.875 0-4.965-.921-6.99-2.109l-.9 5.555C5.175 22.99 8.385 24 11.714 24c2.641 0 4.843-.624 6.328-1.813 1.664-1.305 2.525-3.236 2.525-5.732 0-4.128-2.524-5.851-6.591-7.305z"
                              fill="#635BFF"
                            />
                          </svg>
                        </div>
                        <div className="min-w-0 flex-1">
                          <h3 className="text-lg font-medium text-foreground">
                            Stripe
                          </h3>
                          <p className="text-sm text-muted-foreground mt-1">
                            {i18n.t("paymentSettingsPage.stripeDescription")}
                          </p>
                          {isStripeConnected && stripeAccountDetails && (
                            <div className="mt-3 space-y-2">
                              <div className="flex items-center space-x-2">
                                <CheckCircle2 className="h-4 w-4 text-primary" />
                                <span className="text-sm text-muted-foreground">
                                  {i18n.t("paymentSettingsPage.connectedTo")}{" "}
                                  {stripeAccountDetails.email ||
                                    i18n.t(
                                      "paymentSettingsPage.stripeAccountFallback"
                                    )}
                                </span>
                              </div>
                              {stripeAccountDetails.charges_enabled && (
                                <Badge
                                  variant="secondary"
                                  className="border-border bg-accent text-foreground"
                                >
                                  {i18n.t("paymentSettingsPage.chargesEnabled")}
                                </Badge>
                              )}
                            </div>
                          )}
                        </div>
                      </div>
                      <div className="flex shrink-0 items-center gap-2">
                        {isStripeConnected ? (
                          <>
                            <Badge className="border-border bg-accent text-foreground">
                              {i18n.t("paymentSettingsPage.connected")}
                            </Badge>
                            <Button
                              variant="outline"
                              size="sm"
                              onClick={() => setShowDisconnectDialog(true)}
                              className="border-border text-destructive hover:bg-destructive/10 hover:text-destructive"
                            >
                              {i18n.t("paymentSettingsPage.disconnect")}
                            </Button>
                          </>
                        ) : (
                          <Button
                            onClick={connectStripe}
                            disabled={isConnecting}
                            className="bg-primary hover:bg-primary/90"
                          >
                            {isConnecting ? (
                              <>
                                <Loader2 className="h-4 w-4 mr-2 animate-spin" />
                                {i18n.t("paymentSettingsPage.connecting")}
                              </>
                            ) : (
                              <>
                                {i18n.t("paymentSettingsPage.connectStripe")}
                                <ArrowRight className="h-4 w-4 ml-2" />
                              </>
                            )}
                          </Button>
                        )}
                      </div>
                    </div>
                  </div>

                  <div
                    className="rounded-lg border border-border bg-card p-4 sm:p-6"
                    ref={paypalProviderRef}
                  >
                    <div className="flex flex-col gap-6 lg:flex-row lg:items-start lg:justify-between">
                      <div className="min-w-0 flex-1">
                        <div className="mb-2 flex items-center gap-3">
                          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg border border-border bg-muted">
                            <PaypalIcon className="h-6 w-6" />
                          </div>
                          <div className="flex flex-wrap items-center gap-2">
                            <h3 className="text-lg font-medium text-foreground">
                              {i18n.t("paymentSettingsPage.paypalTitle")}
                            </h3>
                            <Badge
                              variant="secondary"
                              className="border-border bg-accent text-foreground"
                            >
                              {i18n.t("paymentSettingsPage.paypalBadge")}
                            </Badge>
                          </div>
                        </div>
                        <p className="text-sm text-muted-foreground">
                          {i18n.t("paymentSettingsPage.paypalDescription")}
                        </p>

                        <Button
                          asChild
                          variant="outline"
                          size="sm"
                          className="mt-4 bg-background"
                        >
                          <a
                            href={`https://developer.paypal.com/dashboard/applications/${
                              paypalSettings.environment === "sandbox"
                                ? "sandbox"
                                : "live"
                            }`}
                            rel="noreferrer"
                            target="_blank"
                          >
                            {i18n.t("paymentSettingsPage.openPaypalDeveloper")}
                            <ExternalLink className="ml-2 h-4 w-4" />
                          </a>
                        </Button>

                        <div className="mt-5 grid grid-cols-1 gap-4 md:grid-cols-2">
                          <div className="space-y-2">
                            <Label htmlFor="paypal_client_id">
                              {i18n.t("paymentSettingsPage.paypalClientId")}
                            </Label>
                            <Input
                              id="paypal_client_id"
                              value={paypalSettings.clientId}
                              placeholder="AZ..."
                              onChange={e =>
                                updatePaypalSetting("clientId", e.target.value)
                              }
                            />
                          </div>
                          <div className="space-y-2">
                            <Label htmlFor="paypal_client_secret">
                              {i18n.t("paymentSettingsPage.paypalClientSecret")}
                            </Label>
                            <Input
                              id="paypal_client_secret"
                              type="password"
                              value={paypalSettings.clientSecret}
                              placeholder={
                                paypalSettings.clientSecretConfigured
                                  ? i18n.t(
                                      "paymentSettingsPage.secretAlreadySaved"
                                    )
                                  : i18n.t(
                                      "paymentSettingsPage.enterClientSecret"
                                    )
                              }
                              onChange={e =>
                                updatePaypalSetting(
                                  "clientSecret",
                                  e.target.value
                                )
                              }
                            />
                          </div>
                        </div>

                        <div className="mt-5 space-y-4 rounded-lg border border-border bg-muted/30 p-4">
                          <div className="flex items-center justify-between gap-4">
                            <div>
                              <Label
                                htmlFor="paypal_sandbox"
                                className="text-sm font-medium"
                              >
                                {i18n.t("paymentSettingsPage.paypalSandbox")}
                              </Label>
                              <p className="mt-1 text-sm text-muted-foreground">
                                {i18n.t(
                                  "paymentSettingsPage.paypalSandboxHint"
                                )}
                              </p>
                            </div>
                            <Switch
                              id="paypal_sandbox"
                              checked={paypalSettings.environment === "sandbox"}
                              onCheckedChange={checked =>
                                updatePaypalSetting(
                                  "environment",
                                  checked ? "sandbox" : "live"
                                )
                              }
                            />
                          </div>
                          <div className="flex items-center justify-between gap-4">
                            <Label
                              htmlFor="paypal_on_invoices"
                              className="text-sm font-medium"
                            >
                              {i18n.t(
                                "paymentSettingsPage.showPaypalOnInvoices"
                              )}
                            </Label>
                            <Switch
                              id="paypal_on_invoices"
                              checked={paypalSettings.enabledOnInvoices}
                              onCheckedChange={checked =>
                                updatePaypalSetting(
                                  "enabledOnInvoices",
                                  checked
                                )
                              }
                            />
                          </div>
                          <div className="flex items-center justify-between gap-4">
                            <Label
                              htmlFor="paypal_enabled"
                              className="text-sm font-medium"
                            >
                              {i18n.t("paymentSettingsPage.paypalEnabled")}
                            </Label>
                            <Switch
                              id="paypal_enabled"
                              checked={paypalSettings.enabled}
                              disabled={
                                !paypalSettings.connected &&
                                !paypalSettings.clientSecretConfigured &&
                                paypalSettings.clientSecret.length === 0
                              }
                              onCheckedChange={checked =>
                                updatePaypalSetting("enabled", checked)
                              }
                            />
                          </div>
                        </div>

                        <div className="mt-5 space-y-2 text-sm">
                          {paypalSettings.connected &&
                            !paypalSettings.enabled && (
                              <div className="flex items-center gap-2">
                                <AlertCircle className="h-4 w-4 shrink-0 text-muted-foreground" />
                                <span>
                                  {i18n.t(
                                    "paymentSettingsPage.paypalEnableHint"
                                  )}
                                </span>
                              </div>
                            )}
                          {paypalSettings.connected && (
                            <div className="flex items-center gap-2">
                              {paypalSettings.webhookId ? (
                                <>
                                  <CheckCircle2 className="h-4 w-4 shrink-0 text-primary" />
                                  <span>
                                    {i18n.t(
                                      "paymentSettingsPage.paypalWebhookRegistered"
                                    )}
                                  </span>
                                </>
                              ) : (
                                <>
                                  <AlertCircle className="h-4 w-4 shrink-0 text-destructive" />
                                  <span>
                                    {i18n.t(
                                      "paymentSettingsPage.paypalWebhookMissing"
                                    )}
                                  </span>
                                  {paypalSettings.webhookError && (
                                    <span className="text-destructive">
                                      {paypalSettings.webhookError}
                                    </span>
                                  )}
                                </>
                              )}
                            </div>
                          )}
                          <div className="flex flex-col gap-2 text-muted-foreground sm:flex-row sm:items-center">
                            <span>
                              {i18n.t("paymentSettingsPage.paypalWebhookUrl")}:
                            </span>
                            <code className="break-all rounded bg-muted px-2 py-1 text-xs text-foreground">
                              {paypalSettings.webhookUrl || "—"}
                            </code>
                            <div className="flex items-center gap-2">
                              <Button
                                size="sm"
                                variant="outline"
                                className="bg-background"
                                disabled={!paypalSettings.webhookUrl}
                                onClick={() =>
                                  copyText(paypalSettings.webhookUrl)
                                }
                              >
                                <Copy className="mr-2 h-4 w-4" />
                                {i18n.t("paymentSettingsPage.copyWebhookUrl")}
                              </Button>
                              <Button
                                asChild
                                size="sm"
                                variant="outline"
                                className="bg-background"
                              >
                                <a
                                  href="https://developer.paypal.com/dashboard/webhooks"
                                  rel="noreferrer"
                                  target="_blank"
                                >
                                  {i18n.t(
                                    "paymentSettingsPage.openPaypalWebhooks"
                                  )}
                                  <ExternalLink className="ml-2 h-4 w-4" />
                                </a>
                              </Button>
                            </div>
                          </div>
                          <p className="text-muted-foreground">
                            {i18n.t(
                              "paymentSettingsPage.paypalSupportedCurrencies"
                            )}
                          </p>
                        </div>
                      </div>

                      <div className="flex shrink-0 flex-col items-stretch gap-2 sm:flex-row sm:items-center lg:flex-col lg:items-stretch">
                        {paypalSettings.connected && (
                          <>
                            <Badge className="justify-center border-border bg-accent text-foreground">
                              {i18n.t("paymentSettingsPage.connected")}
                            </Badge>
                            <Badge variant="outline" className="justify-center">
                              {i18n.t(
                                paypalSettings.environment === "sandbox"
                                  ? "paymentSettingsPage.paypalEnvironmentSandbox"
                                  : "paymentSettingsPage.paypalEnvironmentLive"
                              )}
                            </Badge>
                          </>
                        )}
                        <Button
                          onClick={savePaypalSettings}
                          disabled={isSavingPaypal}
                        >
                          {isSavingPaypal ? (
                            <>
                              <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                              {i18n.t("paymentSettingsPage.savingPaypal")}
                            </>
                          ) : (
                            i18n.t("paymentSettingsPage.savePaypal")
                          )}
                        </Button>
                        {(paypalSettings.connected ||
                          paypalSettings.clientSecretConfigured) && (
                          <Button
                            variant="outline"
                            size="sm"
                            className="border-border text-destructive hover:bg-destructive/10 hover:text-destructive"
                            onClick={() => setShowPaypalDisconnectDialog(true)}
                          >
                            {i18n.t("paymentSettingsPage.paypalDisconnect")}
                          </Button>
                        )}
                      </div>
                    </div>
                  </div>

                  {/* UPI Provider */}
                  <div className="rounded-lg border border-border bg-card p-4 sm:p-6">
                    <div className="flex flex-col gap-6 lg:flex-row lg:items-start lg:justify-between">
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center gap-3 mb-2">
                          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg border border-border bg-muted">
                            <QrCode className="h-6 w-6 text-primary" />
                          </div>
                          <div className="flex flex-wrap items-center gap-2">
                            <h3 className="text-lg font-medium text-foreground">
                              {i18n.t("paymentSettingsPage.upiTitle")}
                            </h3>
                            <Badge
                              variant="secondary"
                              className="border-border bg-accent text-foreground"
                            >
                              {i18n.t("paymentSettingsPage.freeUpiQr")}
                            </Badge>
                          </div>
                        </div>
                        <div className="min-w-0">
                          <p className="text-sm text-muted-foreground">
                            {i18n.t("paymentSettingsPage.upiDescription")}
                          </p>

                          <div className="mt-5 grid grid-cols-1 gap-4 md:grid-cols-2">
                            <div className="space-y-2">
                              <Label htmlFor="upi_id">
                                {i18n.t("paymentSettingsPage.upiId")}
                              </Label>
                              <Input
                                id="upi_id"
                                value={upiSettings.upiId}
                                placeholder={i18n.t(
                                  "paymentSettingsPage.enterUpiId"
                                )}
                                onChange={e =>
                                  updateUpiSetting("upiId", e.target.value)
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="upi_payee_name">
                                {i18n.t("paymentSettingsPage.payeeName")}
                              </Label>
                              <Input
                                id="upi_payee_name"
                                value={upiSettings.payeeName}
                                placeholder={i18n.t(
                                  "paymentSettingsPage.enterPayeeName"
                                )}
                                onChange={e =>
                                  updateUpiSetting("payeeName", e.target.value)
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="upi_mcc">
                                {i18n.t(
                                  "paymentSettingsPage.merchantCategoryCode"
                                )}
                              </Label>
                              <Input
                                id="upi_mcc"
                                value={upiSettings.merchantCategoryCode}
                                placeholder={i18n.t(
                                  "paymentSettingsPage.merchantCategoryCodeOptional"
                                )}
                                onChange={e =>
                                  updateUpiSetting(
                                    "merchantCategoryCode",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="flex items-end">
                              <div className="flex w-full items-center justify-between py-2">
                                <Label
                                  htmlFor="upi_on_invoices"
                                  className="text-sm font-medium"
                                >
                                  {i18n.t(
                                    "paymentSettingsPage.showUpiOnInvoices"
                                  )}
                                </Label>
                                <Switch
                                  id="upi_on_invoices"
                                  checked={upiSettings.enabledOnInvoices}
                                  onCheckedChange={checked =>
                                    updateUpiSetting(
                                      "enabledOnInvoices",
                                      checked
                                    )
                                  }
                                />
                              </div>
                            </div>
                          </div>

                          <div className="mt-4 flex flex-col gap-3 sm:flex-row sm:items-center">
                            <div className="flex items-center gap-2 py-1">
                              <DeviceMobile className="h-4 w-4 text-muted-foreground" />
                              <Label
                                htmlFor="upi_enabled"
                                className="text-sm font-medium"
                              >
                                {i18n.t("paymentSettingsPage.enableUpi")}
                              </Label>
                              <Switch
                                id="upi_enabled"
                                checked={upiSettings.enabled}
                                disabled={!canEnableUpi}
                                onCheckedChange={checked =>
                                  updateUpiSetting(
                                    "enabled",
                                    canEnableUpi ? checked : false
                                  )
                                }
                              />
                            </div>
                            <Button
                              onClick={saveUpiSettings}
                              disabled={isSavingUpi}
                              className="bg-primary hover:bg-primary/90"
                            >
                              {isSavingUpi ? (
                                <>
                                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                  {i18n.t("paymentSettingsPage.savingUpi")}
                                </>
                              ) : (
                                i18n.t("paymentSettingsPage.saveUpi")
                              )}
                            </Button>
                            <p className="text-sm text-muted-foreground">
                              {i18n.t("paymentSettingsPage.noGatewayFees")}
                            </p>
                          </div>
                        </div>
                      </div>

                      {upiSettings.qrCodeDataUri && (
                        <div
                          className="w-full shrink-0 rounded-lg border border-border bg-card p-4 lg:w-64"
                          data-testid="upi-qr-preview"
                        >
                          <div
                            className="mb-3 flex items-center justify-center rounded-md border border-slate-200 bg-white px-3 py-2"
                            data-testid="upi-logo-surface"
                          >
                            <img
                              alt="Miru"
                              className="h-6"
                              src={MiruLogoWithTextSVG}
                            />
                          </div>
                          <div
                            className="mx-auto flex h-44 w-44 items-center justify-center rounded-md border border-slate-200 bg-white p-2"
                            data-testid="upi-qr-surface"
                          >
                            <img
                              alt="UPI QR code"
                              className="h-40 w-40"
                              src={upiSettings.qrCodeDataUri}
                            />
                          </div>
                          <p className="mt-3 break-all text-center text-sm font-medium text-foreground">
                            {upiSettings.upiId}
                          </p>
                          <div className="mt-3 grid grid-cols-1 gap-2">
                            <Button
                              variant="outline"
                              size="sm"
                              onClick={() => copyText(upiSettings.upiId)}
                            >
                              <Copy className="mr-2 h-4 w-4" />
                              {i18n.t("paymentSettingsPage.copyUpiId")}
                            </Button>
                            <Button
                              variant="outline"
                              size="sm"
                              onClick={() => copyText(upiSettings.paymentLink)}
                            >
                              <Copy className="mr-2 h-4 w-4" />
                              {i18n.t("paymentSettingsPage.copyPaymentLink")}
                            </Button>
                          </div>
                        </div>
                      )}
                    </div>
                  </div>

                  {/* Razorpay Provider */}
                  <div
                    className="rounded-lg border border-border bg-card p-4 sm:p-6"
                    ref={razorpayProviderRef}
                  >
                    <div className="flex flex-col gap-6 lg:flex-row lg:items-start lg:justify-between">
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center gap-3 mb-2">
                          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg border border-border bg-muted">
                            <CreditCard className="h-6 w-6 text-primary" />
                          </div>
                          <div className="flex flex-wrap items-center gap-2">
                            <h3 className="text-lg font-medium text-foreground">
                              {i18n.t("paymentSettingsPage.razorpayTitle")}
                            </h3>
                            <Badge
                              variant="secondary"
                              className="border-border bg-accent text-foreground"
                            >
                              {i18n.t("paymentSettingsPage.indiaPayments")}
                            </Badge>
                          </div>
                        </div>
                        <div className="min-w-0">
                          <p className="text-sm text-muted-foreground">
                            {i18n.t("paymentSettingsPage.razorpayDescription")}
                          </p>

                          <RazorpayConnection
                            onApiKeysBlockedChange={setRazorpayApiKeysBlocked}
                          />

                          <div
                            className={`mt-5 rounded-lg border border-primary/20 bg-primary/5 p-4 ${
                              razorpayApiKeysBlocked ? "hidden" : ""
                            }`}
                          >
                            <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
                              <div>
                                <div className="flex flex-wrap items-center gap-2">
                                  <h4 className="text-sm font-semibold text-foreground">
                                    {i18n.t(
                                      "paymentSettingsPage.razorpayChecklist.title"
                                    )}
                                  </h4>
                                  <Badge
                                    variant="secondary"
                                    className="border-border bg-background text-foreground"
                                  >
                                    {i18n.t(
                                      "paymentSettingsPage.razorpayChecklist.progress",
                                      {
                                        completed: completedRazorpaySteps,
                                        total: razorpayChecklist.length,
                                      }
                                    )}
                                  </Badge>
                                </div>
                                <p className="mt-1 text-sm text-muted-foreground">
                                  {razorpayReadyForInvoices
                                    ? i18n.t(
                                        "paymentSettingsPage.razorpayChecklist.readyDescription"
                                      )
                                    : i18n.t(
                                        "paymentSettingsPage.razorpayChecklist.pendingDescription"
                                      )}
                                </p>
                              </div>
                              <Button
                                asChild
                                size="sm"
                                variant="outline"
                                className="shrink-0 bg-background"
                              >
                                <a
                                  href="https://dashboard.razorpay.com/app/payment-links"
                                  rel="noreferrer"
                                  target="_blank"
                                >
                                  {i18n.t(
                                    "paymentSettingsPage.openRazorpayDashboard"
                                  )}
                                  <ExternalLink className="ml-2 h-4 w-4" />
                                </a>
                              </Button>
                            </div>

                            <div className="mt-4 grid grid-cols-1 gap-3 md:grid-cols-2">
                              {razorpayChecklist.map(step => (
                                <div
                                  className="flex items-start gap-3 rounded-md border border-border bg-background p-3"
                                  key={step.title}
                                >
                                  {step.complete ? (
                                    <CheckCircle2 className="mt-0.5 h-5 w-5 shrink-0 text-primary" />
                                  ) : (
                                    <AlertCircle className="mt-0.5 h-5 w-5 shrink-0 text-muted-foreground" />
                                  )}
                                  <div>
                                    <p className="text-sm font-medium text-foreground">
                                      {step.title}
                                    </p>
                                    <p className="mt-1 text-xs leading-5 text-muted-foreground">
                                      {step.description}
                                    </p>
                                  </div>
                                </div>
                              ))}
                            </div>

                            <div className="mt-4 rounded-md border border-border bg-background p-3">
                              <div className="flex flex-col gap-3 lg:flex-row lg:items-center lg:justify-between">
                                <div className="min-w-0">
                                  <p className="text-sm font-medium text-foreground">
                                    {i18n.t(
                                      "paymentSettingsPage.razorpayWebhookUrl"
                                    )}
                                  </p>
                                  <code className="mt-1 block break-all text-xs text-muted-foreground">
                                    {razorpayWebhookUrl}
                                  </code>
                                  <p className="mt-1 text-xs text-muted-foreground">
                                    {i18n.t(
                                      "paymentSettingsPage.razorpayPaymentWebhookEvents"
                                    )}
                                    : {razorpayPaymentWebhookEvents.join(", ")}
                                  </p>
                                  <code className="mt-1 block break-all text-xs text-muted-foreground">
                                    {razorpayPayoutWebhookUrl}
                                  </code>
                                  <p className="mt-1 text-xs text-muted-foreground">
                                    {i18n.t(
                                      "paymentSettingsPage.razorpayPayoutWebhookEvents"
                                    )}
                                    : {razorpayPayoutWebhookEvents.join(", ")}
                                  </p>
                                </div>
                                <div className="flex flex-wrap gap-2">
                                  <Button
                                    variant="outline"
                                    size="sm"
                                    className="shrink-0 bg-background"
                                    onClick={() =>
                                      copyText(razorpayWebhookSetupText)
                                    }
                                  >
                                    <Copy className="mr-2 h-4 w-4" />
                                    {i18n.t(
                                      "paymentSettingsPage.copyWebhookSetup"
                                    )}
                                  </Button>
                                  <Button
                                    asChild
                                    variant="outline"
                                    size="sm"
                                    className="shrink-0 bg-background"
                                  >
                                    <a
                                      href="https://dashboard.razorpay.com/app/webhooks"
                                      rel="noreferrer"
                                      target="_blank"
                                    >
                                      {i18n.t(
                                        "paymentSettingsPage.openRazorpayWebhooks"
                                      )}
                                      <ExternalLink className="ml-2 h-4 w-4" />
                                    </a>
                                  </Button>
                                  <Button
                                    asChild
                                    variant="outline"
                                    size="sm"
                                    className="shrink-0 bg-background"
                                  >
                                    <a
                                      href="https://x.razorpay.com/"
                                      rel="noreferrer"
                                      target="_blank"
                                    >
                                      {i18n.t(
                                        "paymentSettingsPage.openRazorpayX"
                                      )}
                                      <ExternalLink className="ml-2 h-4 w-4" />
                                    </a>
                                  </Button>
                                </div>
                              </div>
                            </div>
                          </div>

                          <div
                            className={`mt-5 grid grid-cols-1 gap-4 md:grid-cols-2 ${
                              razorpayApiKeysBlocked ? "hidden" : ""
                            }`}
                          >
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_key_id">
                                {i18n.t("paymentSettingsPage.razorpayKeyId")}
                              </Label>
                              <Input
                                id="razorpay_key_id"
                                value={razorpaySettings.keyId}
                                placeholder="rzp_live_..."
                                onChange={e =>
                                  updateRazorpaySetting("keyId", e.target.value)
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_key_secret">
                                {i18n.t(
                                  "paymentSettingsPage.razorpayKeySecret"
                                )}
                              </Label>
                              <Input
                                id="razorpay_key_secret"
                                type="password"
                                value={razorpaySettings.keySecret}
                                placeholder={
                                  razorpaySettings.keySecretConfigured
                                    ? i18n.t(
                                        "paymentSettingsPage.secretAlreadySaved"
                                      )
                                    : i18n.t(
                                        "paymentSettingsPage.enterKeySecret"
                                      )
                                }
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "keySecret",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_webhook_secret">
                                {i18n.t(
                                  "paymentSettingsPage.razorpayWebhookSecret"
                                )}
                              </Label>
                              <Input
                                id="razorpay_webhook_secret"
                                type="password"
                                value={razorpaySettings.webhookSecret}
                                placeholder={
                                  razorpaySettings.webhookSecretConfigured
                                    ? i18n.t(
                                        "paymentSettingsPage.secretAlreadySaved"
                                      )
                                    : i18n.t(
                                        "paymentSettingsPage.enterWebhookSecret"
                                      )
                                }
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "webhookSecret",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_linked_account">
                                {i18n.t("paymentSettingsPage.linkedAccountId")}
                              </Label>
                              <Input
                                id="razorpay_linked_account"
                                value={razorpaySettings.linkedAccountId}
                                placeholder="acc_..."
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "linkedAccountId",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_platform_fee">
                                {i18n.t("paymentSettingsPage.platformFee")}
                              </Label>
                              <Input
                                id="razorpay_platform_fee"
                                min="0"
                                max="30"
                                step="0.1"
                                type="number"
                                value={razorpaySettings.platformFeePercent}
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "platformFeePercent",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="flex items-end">
                              <div className="flex w-full items-center justify-between py-2">
                                <Label
                                  htmlFor="razorpay_on_invoices"
                                  className="text-sm font-medium"
                                >
                                  {i18n.t(
                                    "paymentSettingsPage.showRazorpayOnInvoices"
                                  )}
                                </Label>
                                <Switch
                                  id="razorpay_on_invoices"
                                  checked={razorpaySettings.enabledOnInvoices}
                                  onCheckedChange={checked =>
                                    updateRazorpaySetting(
                                      "enabledOnInvoices",
                                      checked
                                    )
                                  }
                                />
                              </div>
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_payout_account">
                                {i18n.t(
                                  "paymentSettingsPage.payoutAccountNumber"
                                )}
                              </Label>
                              <Input
                                id="razorpay_payout_account"
                                value={razorpaySettings.payoutAccountNumber}
                                placeholder="RazorpayX account number"
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "payoutAccountNumber",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_payroll_api_id">
                                {i18n.t("paymentSettingsPage.payrollApiId")}
                              </Label>
                              <Input
                                id="razorpay_payroll_api_id"
                                inputMode="numeric"
                                value={razorpaySettings.payrollApiId}
                                placeholder="2631"
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "payrollApiId",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_payroll_api_key">
                                {i18n.t("paymentSettingsPage.payrollApiKey")}
                              </Label>
                              <Input
                                id="razorpay_payroll_api_key"
                                type="password"
                                autoComplete="off"
                                value={razorpaySettings.payrollApiKey}
                                placeholder={
                                  razorpaySettings.payrollApiKeyConfigured
                                    ? i18n.t(
                                        "paymentSettingsPage.secretAlreadySaved"
                                      )
                                    : i18n.t(
                                        "paymentSettingsPage.enterPayrollApiKey"
                                      )
                                }
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "payrollApiKey",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_payout_upi">
                                {i18n.t("paymentSettingsPage.payoutUpiId")}
                              </Label>
                              <Input
                                id="razorpay_payout_upi"
                                value={razorpaySettings.payoutUpiId}
                                placeholder="business@upi"
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "payoutUpiId",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="razorpay_payout_purpose">
                                {i18n.t("paymentSettingsPage.payoutPurpose")}
                              </Label>
                              <Input
                                id="razorpay_payout_purpose"
                                value={razorpaySettings.payoutPurpose}
                                placeholder="payout"
                                onChange={e =>
                                  updateRazorpaySetting(
                                    "payoutPurpose",
                                    e.target.value
                                  )
                                }
                              />
                            </div>
                            <div className="flex items-end">
                              <div className="flex w-full items-center justify-between py-2">
                                <Label
                                  htmlFor="razorpay_route_transfers"
                                  className="text-sm font-medium"
                                >
                                  {i18n.t("paymentSettingsPage.routeTransfers")}
                                </Label>
                                <Switch
                                  id="razorpay_route_transfers"
                                  checked={
                                    razorpaySettings.routeTransfersEnabled
                                  }
                                  onCheckedChange={checked =>
                                    updateRazorpaySetting(
                                      "routeTransfersEnabled",
                                      checked
                                    )
                                  }
                                />
                              </div>
                            </div>
                            <div className="flex items-end">
                              <div className="flex w-full items-center justify-between py-2">
                                <Label
                                  htmlFor="razorpay_payouts_enabled"
                                  className="text-sm font-medium"
                                >
                                  {i18n.t("paymentSettingsPage.upiPayouts")}
                                </Label>
                                <Switch
                                  id="razorpay_payouts_enabled"
                                  checked={razorpaySettings.payoutsEnabled}
                                  onCheckedChange={checked =>
                                    updateRazorpaySetting(
                                      "payoutsEnabled",
                                      checked
                                    )
                                  }
                                />
                              </div>
                            </div>
                            <div className="flex items-end">
                              <div className="flex w-full items-center justify-between py-2">
                                <Label
                                  htmlFor="razorpay_queue_payouts"
                                  className="text-sm font-medium"
                                >
                                  {i18n.t("paymentSettingsPage.queuePayouts")}
                                </Label>
                                <Switch
                                  id="razorpay_queue_payouts"
                                  checked={
                                    razorpaySettings.payoutQueueIfLowBalance
                                  }
                                  onCheckedChange={checked =>
                                    updateRazorpaySetting(
                                      "payoutQueueIfLowBalance",
                                      checked
                                    )
                                  }
                                />
                              </div>
                            </div>
                          </div>

                          <div
                            className={`mt-4 flex flex-col gap-3 sm:flex-row sm:items-center ${
                              razorpayApiKeysBlocked ? "hidden" : ""
                            }`}
                          >
                            <div className="flex items-center gap-2 py-1">
                              <DeviceMobile className="h-4 w-4 text-muted-foreground" />
                              <Label
                                htmlFor="razorpay_enabled"
                                className="text-sm font-medium"
                              >
                                {i18n.t("paymentSettingsPage.connected")}
                              </Label>
                              <Switch
                                id="razorpay_enabled"
                                checked={razorpaySettings.enabled}
                                onCheckedChange={checked =>
                                  updateRazorpaySetting("enabled", checked)
                                }
                              />
                            </div>
                            <Button
                              onClick={saveRazorpaySettings}
                              disabled={isSavingRazorpay}
                              className="bg-primary hover:bg-primary/90"
                            >
                              {isSavingRazorpay ? (
                                <>
                                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                  {i18n.t("paymentSettingsPage.savingRazorpay")}
                                </>
                              ) : (
                                i18n.t("paymentSettingsPage.saveRazorpay")
                              )}
                            </Button>
                            <p className="text-sm text-muted-foreground">
                              {i18n.t("paymentSettingsPage.razorpayRouteNote")}
                            </p>
                          </div>
                        </div>
                      </div>
                    </div>
                  </div>

                  {/* QuickBooks Accounting */}
                  <div className="rounded-lg border border-border bg-card p-4 sm:p-6">
                    <div className="flex flex-col gap-6 lg:flex-row lg:items-start lg:justify-between">
                      <div className="min-w-0 flex-1">
                        <div className="mb-2 flex items-center gap-3">
                          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg border border-border bg-muted">
                            <Building2 className="h-6 w-6 text-primary" />
                          </div>
                          <div className="flex flex-wrap items-center gap-2">
                            <h3 className="text-lg font-medium text-foreground">
                              {i18n.t("paymentSettingsPage.quickBooksTitle")}
                            </h3>
                            <Badge
                              variant="secondary"
                              className="border-border bg-accent text-foreground"
                            >
                              {quickBooksSettings.connected
                                ? i18n.t("paymentSettingsPage.connected")
                                : i18n.t(
                                    "paymentSettingsPage.quickBooksAccounting"
                                  )}
                            </Badge>
                          </div>
                        </div>

                        <p className="text-sm text-muted-foreground">
                          {i18n.t("paymentSettingsPage.quickBooksDescription")}
                        </p>

                        {!quickBooksSettings.configured && (
                          <Alert className="mt-5 border-primary/20 bg-primary/5">
                            <AlertCircle className="h-4 w-4" />
                            <AlertTitle>
                              {i18n.t(
                                "paymentSettingsPage.quickBooksSetupRequired"
                              )}
                            </AlertTitle>
                            <AlertDescription>
                              {i18n.t(
                                "paymentSettingsPage.quickBooksSetupDescription"
                              )}
                            </AlertDescription>
                          </Alert>
                        )}

                        {quickBooksSettings.connected && (
                          <div className="mt-5 space-y-5">
                            <div className="grid grid-cols-1 gap-3 md:grid-cols-3">
                              <div className="rounded-md border border-border bg-background p-3">
                                <p className="text-xs text-muted-foreground">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksCompany"
                                  )}
                                </p>
                                <p className="mt-1 truncate text-sm font-medium text-foreground">
                                  {quickBooksSettings.companyName ||
                                    quickBooksSettings.realmId ||
                                    i18n.t(
                                      "paymentSettingsPage.quickBooksConnectedCompany"
                                    )}
                                </p>
                              </div>
                              <div className="rounded-md border border-border bg-background p-3">
                                <p className="text-xs text-muted-foreground">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksEnvironment"
                                  )}
                                </p>
                                <p className="mt-1 text-sm font-medium capitalize text-foreground">
                                  {quickBooksSettings.environment}
                                </p>
                              </div>
                              <div className="rounded-md border border-border bg-background p-3">
                                <p className="text-xs text-muted-foreground">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksRealm"
                                  )}
                                </p>
                                <p className="mt-1 truncate text-sm font-medium text-foreground">
                                  {quickBooksSettings.realmId}
                                </p>
                              </div>
                            </div>

                            <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
                              <div className="space-y-2">
                                <Label htmlFor="quickbooks_income_account_id">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksIncomeAccount"
                                  )}
                                </Label>
                                <Input
                                  id="quickbooks_income_account_id"
                                  value={quickBooksSettings.incomeAccountId}
                                  onChange={event =>
                                    updateQuickBooksSetting(
                                      "incomeAccountId",
                                      event.target.value
                                    )
                                  }
                                  placeholder="79"
                                />
                              </div>
                              <div className="space-y-2">
                                <Label htmlFor="quickbooks_ar_account_id">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksArAccount"
                                  )}
                                </Label>
                                <Input
                                  id="quickbooks_ar_account_id"
                                  value={
                                    quickBooksSettings.accountsReceivableAccountId
                                  }
                                  onChange={event =>
                                    updateQuickBooksSetting(
                                      "accountsReceivableAccountId",
                                      event.target.value
                                    )
                                  }
                                  placeholder="84"
                                />
                              </div>
                              <div className="space-y-2">
                                <Label htmlFor="quickbooks_deposit_account_id">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksDepositAccount"
                                  )}
                                </Label>
                                <Input
                                  id="quickbooks_deposit_account_id"
                                  value={quickBooksSettings.depositAccountId}
                                  onChange={event =>
                                    updateQuickBooksSetting(
                                      "depositAccountId",
                                      event.target.value
                                    )
                                  }
                                  placeholder="35"
                                />
                              </div>
                              <div className="space-y-2">
                                <Label htmlFor="quickbooks_service_item_id">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksServiceItem"
                                  )}
                                </Label>
                                <Input
                                  id="quickbooks_service_item_id"
                                  value={quickBooksSettings.serviceItemId}
                                  onChange={event =>
                                    updateQuickBooksSetting(
                                      "serviceItemId",
                                      event.target.value
                                    )
                                  }
                                  placeholder="1"
                                />
                              </div>
                              <div className="space-y-2">
                                <Label htmlFor="quickbooks_tax_code_id">
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksTaxCode"
                                  )}
                                </Label>
                                <Input
                                  id="quickbooks_tax_code_id"
                                  value={quickBooksSettings.taxCodeId}
                                  onChange={event =>
                                    updateQuickBooksSetting(
                                      "taxCodeId",
                                      event.target.value
                                    )
                                  }
                                  placeholder="TAX"
                                />
                              </div>
                            </div>
                          </div>
                        )}
                      </div>

                      <div className="flex shrink-0 flex-col gap-2 sm:flex-row lg:flex-col">
                        {quickBooksSettings.connected ? (
                          <>
                            <Button
                              onClick={saveQuickBooksSettings}
                              disabled={isSavingQuickBooks}
                              className="bg-primary hover:bg-primary/90"
                            >
                              {isSavingQuickBooks ? (
                                <>
                                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksSaving"
                                  )}
                                </>
                              ) : (
                                i18n.t(
                                  "paymentSettingsPage.quickBooksSaveMappings"
                                )
                              )}
                            </Button>
                            <Button
                              variant="outline"
                              onClick={syncQuickBooksWorkspace}
                              disabled={isSyncingQuickBooks}
                            >
                              {isSyncingQuickBooks ? (
                                <>
                                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                  {i18n.t(
                                    "paymentSettingsPage.quickBooksSyncing"
                                  )}
                                </>
                              ) : (
                                <>
                                  <ArrowsClockwise className="mr-2 h-4 w-4" />
                                  {i18n.t("paymentSettingsPage.quickBooksSync")}
                                </>
                              )}
                            </Button>
                            <Button
                              variant="outline"
                              onClick={disconnectQuickBooks}
                              disabled={isDisconnectingQuickBooks}
                            >
                              {isDisconnectingQuickBooks ? (
                                <>
                                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                  {i18n.t("paymentSettingsPage.disconnecting")}
                                </>
                              ) : (
                                i18n.t("paymentSettingsPage.disconnect")
                              )}
                            </Button>
                          </>
                        ) : (
                          <Button
                            onClick={connectQuickBooks}
                            disabled={
                              !quickBooksSettings.configured ||
                              isConnectingQuickBooks
                            }
                            className="bg-primary hover:bg-primary/90"
                          >
                            {isConnectingQuickBooks ? (
                              <>
                                <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                                {i18n.t(
                                  "paymentSettingsPage.quickBooksConnecting"
                                )}
                              </>
                            ) : (
                              <>
                                {i18n.t(
                                  "paymentSettingsPage.quickBooksConnect"
                                )}
                                <ArrowRight className="ml-2 h-4 w-4" />
                              </>
                            )}
                          </Button>
                        )}
                      </div>
                    </div>
                  </div>

                  {/* Features List */}
                  <div className="border-t pt-6">
                    <h4 className="text-sm font-medium text-foreground mb-3">
                      {i18n.t("paymentSettingsPage.featuresTitle")}
                    </h4>
                    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                      <div className="flex items-start space-x-3">
                        <Shield className="mt-0.5 h-5 w-5 text-primary" />
                        <div>
                          <p className="text-sm font-medium text-foreground">
                            {i18n.t("paymentSettingsPage.features.secureTitle")}
                          </p>
                          <p className="text-sm text-muted-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.secureDescription"
                            )}
                          </p>
                        </div>
                      </div>
                      <div className="flex items-start space-x-3">
                        <Building2 className="mt-0.5 h-5 w-5 text-primary" />
                        <div>
                          <p className="text-sm font-medium text-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.currenciesTitle"
                            )}
                          </p>
                          <p className="text-sm text-muted-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.currenciesDescription"
                            )}
                          </p>
                        </div>
                      </div>
                      <div className="flex items-start space-x-3">
                        <CreditCard className="mt-0.5 h-5 w-5 text-primary" />
                        <div>
                          <p className="text-sm font-medium text-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.methodsTitle"
                            )}
                          </p>
                          <p className="text-sm text-muted-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.methodsDescription"
                            )}
                          </p>
                        </div>
                      </div>
                      <div className="flex items-start space-x-3">
                        <CheckCircle2 className="mt-0.5 h-5 w-5 text-primary" />
                        <div>
                          <p className="text-sm font-medium text-foreground">
                            {i18n.t("paymentSettingsPage.features.setupTitle")}
                          </p>
                          <p className="text-sm text-muted-foreground">
                            {i18n.t(
                              "paymentSettingsPage.features.setupDescription"
                            )}
                          </p>
                        </div>
                      </div>
                    </div>
                  </div>
                </div>
              )}
            </CardContent>
          </Card>

          {/* Help Section */}
          <Card className="border-border bg-card">
            <CardHeader>
              <CardTitle className="text-lg">
                {i18n.t("paymentSettingsPage.helpTitle")}
              </CardTitle>
            </CardHeader>
            <CardContent>
              <p className="text-sm text-muted-foreground mb-4">
                {i18n.t("paymentSettingsPage.helpDescription")}
              </p>
              <div className="flex flex-col sm:flex-row gap-3">
                <Button variant="outline" className="bg-card">
                  <ExternalLink className="h-4 w-4 mr-2" />
                  {i18n.t("paymentSettingsPage.viewDocumentation")}
                </Button>
                <Button asChild variant="outline" className="bg-card">
                  <a href={MIRU_APP_SUPPORT_EMAIL_ID}>
                    {i18n.t("paymentSettingsPage.contactSupport")}
                  </a>
                </Button>
              </div>
            </CardContent>
          </Card>
        </div>
      </div>

      {/* Disconnect Confirmation Dialog */}
      <Dialog
        open={showDisconnectDialog}
        onOpenChange={setShowDisconnectDialog}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>
              {i18n.t("paymentSettingsPage.disconnectDialogTitle")}
            </DialogTitle>
            <DialogDescription>
              {i18n.t("paymentSettingsPage.disconnectDialogDescription")}
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setShowDisconnectDialog(false)}
              disabled={isDisconnecting}
            >
              {i18n.t("cancel")}
            </Button>
            <Button
              variant="destructive"
              onClick={disconnectStripe}
              disabled={isDisconnecting}
            >
              {isDisconnecting ? (
                <>
                  <Loader2 className="h-4 w-4 mr-2 animate-spin" />
                  {i18n.t("paymentSettingsPage.disconnecting")}
                </>
              ) : (
                i18n.t("paymentSettingsPage.disconnect")
              )}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
      <Dialog
        open={showPaypalDisconnectDialog}
        onOpenChange={setShowPaypalDisconnectDialog}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>
              {i18n.t("paymentSettingsPage.paypalDisconnectDialogTitle")}
            </DialogTitle>
            <DialogDescription>
              {i18n.t("paymentSettingsPage.paypalDisconnectDialogDescription")}
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setShowPaypalDisconnectDialog(false)}
              disabled={isDisconnectingPaypal}
            >
              {i18n.t("cancel")}
            </Button>
            <Button
              variant="destructive"
              onClick={disconnectPaypal}
              disabled={isDisconnectingPaypal}
            >
              {isDisconnectingPaypal ? (
                <>
                  <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                  {i18n.t("paymentSettingsPage.paypalDisconnecting")}
                </>
              ) : (
                i18n.t("paymentSettingsPage.paypalDisconnect")
              )}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
};

export default OrganizationPaymentSettingsPage;
