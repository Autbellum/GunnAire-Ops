#!/usr/bin/env python3
"""Small GunnAire Ops backend for shared users, roles, documents, and field payment records."""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import html
import json
import math
import os
import re
import secrets
import shutil
import sqlite3
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlparse

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa, utils

try:
    from Backend import maintenance, hood_review
    from Backend.bounded_http_server import BoundedBusinessServer
    from Backend import payment_attempts, catalog_publications, customer_publications, billing_publications, billing_estimate_jobs, billing_native, qbo_link_adoption, field_payment_review
    from Backend import customer_accounts, transactional_email
    from Backend.customer_account_portal import PORTAL_HTML as CUSTOMER_ACCOUNT_PORTAL_HTML
    from Backend.billing_provider import BillingQBOProvider
    from Backend import google_connections, google_mail, qbo_change_capture, qbo_document_uploads, billing_pdf_archive_ledger, billing_pdf_archive_routes, billing_pdf_artifacts
    from Backend import document_storage, document_upload_storage, document_upload_encoding, document_allocation
    from Backend import backup_backend, storage_keyring, rotation_gate, storage_keyring_file
    from Backend import staff_owner_field_edits
    from Backend import staff_workspace_field_updates
    from Backend import staff_invoice_lines
    from Backend import staff_owner_invoice_applications
    from Backend.qbo_document_provider import DocumentQBOProvider
    from Backend import time_worker_mappings, time_publications, cloudkit_staff_shares, staff_replica, staff_workspace_source, staff_workspace_selections, staff_billing_delivery, staff_workspace_delivery, staff_workspace_cloud, staff_workspace_media, staff_workspace_commands
    from Backend.time_worker_provider import TimeWorkerQBOProvider
    from Backend.time_publication_provider import TimeQBOProvider
except ModuleNotFoundError:
    import maintenance
    import hood_review
    from bounded_http_server import BoundedBusinessServer
    import payment_attempts  # Direct launch from the Backend directory.
    import field_payment_review
    import catalog_publications
    import customer_publications
    import billing_publications
    import billing_estimate_jobs
    import billing_native
    import qbo_link_adoption
    import customer_accounts
    import transactional_email
    from customer_account_portal import PORTAL_HTML as CUSTOMER_ACCOUNT_PORTAL_HTML
    from billing_provider import BillingQBOProvider
    import google_connections
    import document_storage
    import document_upload_storage
    import document_upload_encoding
    import document_allocation
    import backup_backend
    import storage_keyring
    import rotation_gate
    import storage_keyring_file
    import staff_owner_field_edits
    import staff_workspace_field_updates
    import staff_invoice_lines
    import staff_owner_invoice_applications
    import google_mail
    import qbo_change_capture
    import qbo_document_uploads
    import billing_pdf_archive_ledger
    import billing_pdf_archive_routes
    import billing_pdf_artifacts
    from qbo_document_provider import DocumentQBOProvider
    import time_worker_mappings
    import time_publications
    import cloudkit_staff_shares
    import staff_replica
    import staff_workspace_source
    import staff_workspace_selections
    import staff_billing_delivery
    import staff_workspace_delivery
    import staff_workspace_cloud
    import staff_workspace_media
    import staff_workspace_commands
    from time_worker_provider import TimeWorkerQBOProvider
    from time_publication_provider import TimeQBOProvider


HOST = os.environ.get("GUNNAIRE_BACKEND_HOST", "0.0.0.0")
SERVICE_VERSION = "2026.12.16.1"
# Managed hosts such as Render supply PORT. Keep the GunnAire setting first so
# local/LAN deployments remain deterministic.
PORT = int(os.environ.get("GUNNAIRE_BACKEND_PORT", os.environ.get("PORT", "8787")))
API_TOKEN = os.environ.get("GUNNAIRE_BACKEND_API_TOKEN", "")
AUTH_MODE = os.environ.get("GUNNAIRE_BACKEND_AUTH_MODE", "api-token").strip().lower()
PRIMARY_ADMIN_EMAIL = os.environ.get("GUNNAIRE_PRIMARY_ADMIN_EMAIL", "eric.gunn@gunnaire.com").strip().lower()
GOOGLE_CLIENT_ID = os.environ.get("GUNNAIRE_GOOGLE_CLIENT_ID", "").strip()
GOOGLE_ALLOWED_DOMAIN = os.environ.get("GUNNAIRE_GOOGLE_ALLOWED_DOMAIN", "gunnaire.com").strip().lower()
GOOGLE_WEB_CLIENT_ID = os.environ.get("GUNNAIRE_GOOGLE_WEB_CLIENT_ID", "").strip()
GOOGLE_WEB_CLIENT_SECRET = os.environ.get("GUNNAIRE_GOOGLE_WEB_CLIENT_SECRET", "").strip()
GOOGLE_WEB_REDIRECT_URI = os.environ.get("GUNNAIRE_GOOGLE_WEB_REDIRECT_URI", "").strip()
GOOGLE_TOKEN_ENCRYPTION_KEY = os.environ.get("GUNNAIRE_GOOGLE_TOKEN_ENCRYPTION_KEY", "").strip()
GOOGLE_STORAGE_KEYRING = os.environ.get("GUNNAIRE_GOOGLE_STORAGE_KEYRING", "").strip()
APPLE_CLIENT_ID = os.environ.get("GUNNAIRE_APPLE_CLIENT_ID", "com.gunnaire.businesssuite").strip()
APPLE_ISSUER = "https://appleid.apple.com"
APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys"
APPLE_JWKS_CACHE_SECONDS = min(max(int(os.environ.get("GUNNAIRE_APPLE_JWKS_CACHE_SECONDS", "21600")), 300), 86400)
APP_SESSION_DAYS = min(max(int(os.environ.get("GUNNAIRE_APP_SESSION_DAYS", "30")), 1), 30)
CLOUDKIT_CONTAINER_ID = "iCloud.com.gunnaire.businesssuite"
WORKSPACE_APPROVAL_MAX_SESSION_AGE_SECONDS = 600
APPLE_JWKS_CACHE: dict[str, object] = {"expires_at": 0.0, "keys": {}}
APPLE_JWKS_LOCK = threading.Lock()
APPLE_ACCOUNT_EVENT_TYPES = {
    "email-disabled",
    "email-enabled",
    "consent-revoked",
    "account-deleted",
}
PUSH_TOKEN_ENCRYPTION_KEY = os.environ.get("GUNNAIRE_PUSH_TOKEN_ENCRYPTION_KEY", "").strip()
PUSH_STORAGE_KEYRING = os.environ.get("GUNNAIRE_PUSH_STORAGE_KEYRING", "").strip()
APNS_TEAM_ID = os.environ.get("GUNNAIRE_APNS_TEAM_ID", "").strip()
APNS_KEY_ID = os.environ.get("GUNNAIRE_APNS_KEY_ID", "").strip()
APNS_PRIVATE_KEY_BASE64 = os.environ.get("GUNNAIRE_APNS_PRIVATE_KEY_BASE64", "").strip()
APNS_PRODUCTION_KEY_ID = os.environ.get("GUNNAIRE_APNS_PRODUCTION_KEY_ID", "").strip()
APNS_PRODUCTION_PRIVATE_KEY_BASE64 = os.environ.get("GUNNAIRE_APNS_PRODUCTION_PRIVATE_KEY_BASE64", "").strip()
APNS_SANDBOX_KEY_ID = os.environ.get("GUNNAIRE_APNS_SANDBOX_KEY_ID", "").strip()
APNS_SANDBOX_PRIVATE_KEY_BASE64 = os.environ.get("GUNNAIRE_APNS_SANDBOX_PRIVATE_KEY_BASE64", "").strip()
APNS_TOPIC = os.environ.get("GUNNAIRE_APNS_TOPIC", "com.gunnaire.businesssuite").strip()
APNS_DELIVERY_BATCH_SIZE = min(max(int(os.environ.get("GUNNAIRE_APNS_DELIVERY_BATCH_SIZE", "50")), 1), 200)
APNS_WORKER_INTERVAL_SECONDS = min(max(int(os.environ.get("GUNNAIRE_APNS_WORKER_INTERVAL_SECONDS", "15")), 5), 300)
APNS_AUTH_TOKEN_CACHE: dict[str, dict[str, object]] = {}
APNS_AUTH_TOKEN_LOCK = threading.Lock()
APNS_AUTH_TOKEN_REFRESH_AGE_SECONDS = 50 * 60
APNS_PROVIDER_TOKEN_REFRESH_REASONS = {
    "ExpiredProviderToken",
    "InvalidProviderToken",
    "MissingProviderToken",
}
PUSH_DELIVERY_LOCK = threading.Lock()
PUSH_DELIVERY_WAKE_EVENT = threading.Event()
BILLING_ESTIMATE_WAKE_EVENT = threading.Event()
DATA_ROOT_RAW = os.environ.get("GUNNAIRE_BACKEND_DATA_DIR", "").strip()
DATA_ROOT = Path(DATA_ROOT_RAW).expanduser() if DATA_ROOT_RAW else None
DB_PATH = Path(
    os.environ.get(
        "GUNNAIRE_BACKEND_DB",
        str(DATA_ROOT / "gunnaire_backend.sqlite3") if DATA_ROOT else "gunnaire_backend.sqlite3",
    )
).expanduser()
STORAGE_ROOT = Path(
    os.environ.get(
        "GUNNAIRE_BACKEND_STORAGE",
        str(DATA_ROOT / "storage") if DATA_ROOT else "storage",
    )
).expanduser()
BACKUP_STATUS_PATH = Path(
    os.environ.get(
        "GUNNAIRE_BACKUP_STATUS_FILE",
        str(DATA_ROOT / "backup_status.json") if DATA_ROOT else "backup_status.json",
    )
).expanduser()
BACKUP_MAX_AGE_HOURS = min(max(int(os.environ.get("GUNNAIRE_BACKUP_MAX_AGE_HOURS", "24")), 1), 24 * 30)
# In-service automatic backups: verified artifacts written beside the live data
# (default <data dir>/backups) whenever the latest verified backup reaches the
# interval. The interval stays below the readiness target so a backup is never
# reported stale merely because the worker's next check has not run yet.
BACKUP_DIRECTORY_RAW = os.environ.get("GUNNAIRE_BACKUP_DIR", "").strip()
BACKUP_DIRECTORY = (
    Path(BACKUP_DIRECTORY_RAW).expanduser()
    if BACKUP_DIRECTORY_RAW
    else (DATA_ROOT / "backups" if DATA_ROOT else None)
)
BACKUP_AUTOMATION_ENABLED = os.environ.get("GUNNAIRE_BACKUP_AUTOMATION", "on").strip().lower() not in {"off", "false", "0", "no"}
BACKUP_WORKER_CHECK_SECONDS = min(max(int(os.environ.get("GUNNAIRE_BACKUP_WORKER_CHECK_SECONDS", "900")), 30), 6 * 3600)
# The interval plus one check cadence must fit inside the readiness target so
# a backup is never reported stale merely because the next check is pending.
BACKUP_INTERVAL_HOURS = min(
    max(int(os.environ.get("GUNNAIRE_BACKUP_INTERVAL_HOURS", "20")), 1),
    max(BACKUP_MAX_AGE_HOURS - math.ceil(BACKUP_WORKER_CHECK_SECONDS / 3600) - 1, 1),
)
BACKUP_RETAIN_COUNT = min(max(int(os.environ.get("GUNNAIRE_BACKUP_RETAIN_COUNT", "3")), 1), 30)
BACKUP_WORKER_STARTUP_DELAY_SECONDS = min(max(int(os.environ.get("GUNNAIRE_BACKUP_WORKER_STARTUP_DELAY_SECONDS", "90")), 0), 3600)
BACKUP_AUTOMATION_STATUS_PATH = BACKUP_STATUS_PATH.with_name("backup_automation.json")
# Worker-created artifacts carry their own prefix so retention and the
# partial-artifact sweep never touch an operator's manual gunnaire-backup-* copy.
BACKUP_ARTIFACT_PREFIX = "gunnaire-auto-backup-"
BACKUP_PARTIAL_ARTIFACT_MAX_AGE_SECONDS = 6 * 3600
BACKUP_FREE_SPACE_MULTIPLIER = 2
BACKUP_FREE_SPACE_RESERVE_BYTES = 64 * 1024 * 1024
BACKUP_LOCK = threading.Lock()
BACKUP_WAKE_EVENT = threading.Event()
BACKUP_WORKER_STOP_EVENT = threading.Event()
QBO_CLIENT_ID = os.environ.get("GUNNAIRE_QBO_CLIENT_ID", "").strip()
QBO_CLIENT_SECRET = os.environ.get("GUNNAIRE_QBO_CLIENT_SECRET", "").strip()
QBO_REDIRECT_URI = os.environ.get("GUNNAIRE_QBO_REDIRECT_URI", "").strip()
QBO_ENVIRONMENT = os.environ.get("GUNNAIRE_QBO_ENVIRONMENT", "sandbox").strip().lower()
# A valid Fernet key is required before the confidential bridge persists a
# rotating QBO refresh token. This deliberately fails closed instead of
# downgrading production credentials to plaintext SQLite storage.
QBO_TOKEN_ENCRYPTION_KEY = os.environ.get("GUNNAIRE_QBO_TOKEN_ENCRYPTION_KEY", "").strip()
QBO_STORAGE_KEYRING = os.environ.get("GUNNAIRE_QBO_STORAGE_KEYRING", "").strip()
QBO_WEBHOOK_VERIFIER_TOKEN = os.environ.get("GUNNAIRE_QBO_WEBHOOK_VERIFIER_TOKEN", "").strip()
QBO_WEBHOOK_MAX_BYTES = min(max(int(os.environ.get("GUNNAIRE_QBO_WEBHOOK_MAX_BYTES", str(1024 * 1024))), 1024), 5 * 1024 * 1024)
CUSTOMER_PORTAL_RESPONSE_MAX_BYTES = min(
    max(int(os.environ.get("GUNNAIRE_CUSTOMER_PORTAL_RESPONSE_MAX_BYTES", "4096")), 512),
    16 * 1024,
)
QBO_TOKEN_ENDPOINT = "https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer"
QBO_REVOCATION_ENDPOINT = "https://developer.api.intuit.com/v2/oauth2/tokens/revoke"
QBO_PAYMENT_READ_LOCK = threading.Lock()
QBO_ACCOUNTING_REFERENCE_PATTERN = re.compile(r"[A-Za-z0-9._:-]{1,128}")
QBO_SALES_ITEM_TYPES = {
    "service": "Service",
    "inventory": "Inventory",
    "noninventory": "NonInventory",
    "bundle": "Bundle",
    "group": "Group",
    "othercharge": "OtherCharge",
}
QBO_INCOME_ACCOUNT_TYPES = {
    "income": "Income",
    "other income": "Other Income",
}
QBO_EXPENSE_ACCOUNT_TYPES = {
    "expense": "Expense",
    "other expense": "Other Expense",
    "cost of goods sold": "Cost of Goods Sold",
}
QBO_AP_ACCOUNT_TYPES = {"accounts payable": "Accounts Payable"}
SUPPLIER_CONNECTOR_IDEMPOTENCY_PATTERN = re.compile(r"[A-Za-z0-9._:-]{16,128}")
SUPPLIER_CONNECTOR_CONTRACT_VERSION = 2
SUPPLIER_CONNECTOR_MAX_REQUEST_BYTES = min(
    max(int(os.environ.get("GUNNAIRE_SUPPLIER_CONNECTOR_MAX_REQUEST_BYTES", str(64 * 1024))), 1024),
    256 * 1024,
)
SUPPLIER_CONNECTOR_DEFINITIONS: dict[str, dict[str, object]] = {
    "johnstoneDirectConnect": {
        "displayName": "Johnstone Supply DirectConnect",
        "provider": "Johnstone Supply",
        "statusWhenUnavailable": "onboardingRequired",
        "detailWhenUnavailable": "Johnstone publishes DirectConnect as an account-representative provisioned ordering path using consistently formatted data or file attachments; no public self-service API specification is published.",
        "capabilities": ["purchaseOrders"],
        "accessModel": "accountRepresentativeProvisioned",
        "integrationProtocol": "formattedDataOrFile",
        "publicAPIDocumented": False,
        "onboardingRequirements": [
            "Active Johnstone business account and local-store relationship",
            "Johnstone account-representative approval and branch/account mapping",
            "Agreed consistently formatted transmission or file format",
            "Provider test-order, acknowledgement, and reconciliation acceptance",
        ],
        "publicDocumentationReviewedAt": "2026-09-02",
        "onboardingURL": "https://www.johnstonesupply.com/store101/ecommerce-tools",
    },
    "johnstonePunchOut": {
        "displayName": "Johnstone Supply Punch-out",
        "provider": "Johnstone Supply",
        "statusWhenUnavailable": "onboardingRequired",
        "detailWhenUnavailable": "Johnstone publishes customer-specific Punch-out catalogs using standards such as cXML, with real-time account pricing and availability; setup is provisioned through the account representative.",
        "capabilities": ["catalog", "priceAvailability", "purchaseOrders"],
        "accessModel": "customerSpecificProvisioning",
        "integrationProtocol": "cXMLPunchOut",
        "publicAPIDocumented": False,
        "onboardingRequirements": [
            "Active Johnstone business account and local-store relationship",
            "Johnstone account-representative approval",
            "Customer-specific cXML Punch-out agreement and test configuration",
            "Catalog, pricing, availability, cart, order, and reconciliation acceptance",
        ],
        "publicDocumentationReviewedAt": "2026-09-02",
        "onboardingURL": "https://www.johnstonesupply.com/store101/ecommerce-tools",
    },
    "lennoxPartner": {
        "displayName": "Lennox Procurement",
        "provider": "Lennox",
        "statusWhenUnavailable": "thirdPartyOnly",
        "detailWhenUnavailable": "Lennox currently publishes this catalog/procurement integration for ServiceTitan, its preferred and exclusive field-service-management partner; full procurement is waitlisted. No direct GunnAire API specification is published.",
        "capabilities": ["catalog", "priceAvailability", "purchaseOrders"],
        "accessModel": "exclusiveThirdParty",
        "integrationProtocol": "serviceTitanMarketplace",
        "publicAPIDocumented": False,
        "onboardingRequirements": [
            "Separate written Lennox authorization for a GunnAire integration",
            "Provider-issued technical specification and non-production test account",
            "Catalog, account pricing, availability, branch, and order entitlements",
            "Provider acceptance for submission, recovery, rejection, and reconciliation",
        ],
        "publicDocumentationReviewedAt": "2026-09-02",
        "onboardingURL": "https://www.lennoxpros.com/news/field-service-manangement-hvac",
    },
    "carrierEnterprise": {
        "displayName": "Carrier Enterprise Procurement",
        "provider": "Carrier Enterprise",
        "statusWhenUnavailable": "onboardingRequired",
        "detailWhenUnavailable": "Carrier publishes a developer portal with application and API-key registration, but a public Carrier Enterprise distributor catalog, account-pricing, availability, and purchase-order contract has not been verified. Obtain written Carrier Enterprise approval and the applicable API specification before enabling this adapter.",
        "capabilities": ["catalog", "priceAvailability", "purchaseOrders"],
        "accessModel": "providerApprovedApplication",
        "integrationProtocol": "providerDocumented",
        "publicAPIDocumented": False,
        "onboardingRequirements": [
            "Active Carrier Enterprise business account and branch relationship",
            "Carrier Enterprise approval for a GunnAire developer application",
            "Provider-issued API key, non-production environment, and account/branch entitlements",
            "Catalog, pricing, availability, submission, recovery, and reconciliation acceptance",
        ],
        "publicDocumentationReviewedAt": "2026-09-03",
        "onboardingURL": "https://developer.carrier.com/",
    },
    "genericCatalog": {
        "displayName": "Generic Supplier Catalog",
        "provider": "Approved supplier",
        "statusWhenUnavailable": "adapterRequired",
        "detailWhenUnavailable": "Install an approved server adapter for the supplier's documented catalog and ordering contract.",
        "capabilities": ["catalog", "priceAvailability", "purchaseOrders"],
        "accessModel": "supplierSpecific",
        "integrationProtocol": "providerDocumented",
        "publicAPIDocumented": None,
        "onboardingRequirements": [
            "Supplier-approved API, EDI, Punch-out, or file-exchange specification",
            "Non-production credentials and account/branch entitlements",
            "Documented idempotency, acknowledgement, and recovery behavior",
            "Provider sandbox and GunnAire reconciliation acceptance",
        ],
        "publicDocumentationReviewedAt": None,
        "onboardingURL": None,
    },
}


class SupplierConnectorFailure(Exception):
    """Structured adapter failure that never exposes supplier response bodies or credentials."""

    def __init__(self, code: str, message: str, *, outcome_unknown: bool = False) -> None:
        super().__init__(message)
        self.code = code
        self.safe_message = message
        self.outcome_unknown = outcome_unknown


class SupplierConnectorAdapter:
    """Provider adapters are injected server-side after commercial onboarding.

    Implementations must use the supplied idempotency key with the provider, must not
    return credentials or raw provider payloads, and must recover an uncertain request
    before GunnAire permits any retry for the same key.
    """

    kind: str = ""

    def submit_order(self, order: dict[str, object], idempotency_key: str) -> dict[str, object]:
        raise NotImplementedError

    def recover_order(self, order: dict[str, object], idempotency_key: str) -> dict[str, object] | None:
        return None


SUPPLIER_CONNECTOR_ADAPTERS: dict[str, SupplierConnectorAdapter] = {}
SUPPORTED_COMMUNICATION_WORKFLOWS = {
    "general",
    "estimateFollowUp",
    "paymentReminder",
    "appointmentConfirmation",
    "technicianEnRoute",
    "technicianArrival",
    "workInProgress",
    "serviceFollowUp",
    "maintenanceVisitReminder",
    "maintenanceRenewal",
    "postJobReview",
    "receipt",
    "customerDocument",
}
PUBLIC_BOOKING_ENABLED = os.environ.get("GUNNAIRE_PUBLIC_BOOKING_ENABLED", "false").strip().lower() == "true"
PUBLIC_BOOKING_RATE_LIMIT = int(os.environ.get("GUNNAIRE_PUBLIC_BOOKING_RATE_LIMIT", "5"))
PUBLIC_BOOKING_RATE_WINDOW_SECONDS = int(os.environ.get("GUNNAIRE_PUBLIC_BOOKING_RATE_WINDOW_SECONDS", "3600"))
PUBLIC_BOOKING_ATTEMPTS: dict[str, list[float]] = {}
PUBLIC_BOOKING_LOCK = threading.Lock()
CUSTOMER_PORTAL_ENABLED = os.environ.get("GUNNAIRE_CUSTOMER_PORTAL_ENABLED", "false").strip().lower() == "true"
CUSTOMER_PORTAL_BASE_URL = os.environ.get("GUNNAIRE_CUSTOMER_PORTAL_BASE_URL", "").strip().rstrip("/")
CUSTOMER_PORTAL_MAX_DAYS = min(max(int(os.environ.get("GUNNAIRE_CUSTOMER_PORTAL_MAX_DAYS", "30")), 1), 90)
CUSTOMER_FINANCING_CONTRACT_VERSION = 1
CUSTOMER_FINANCING_ENABLED = os.environ.get("GUNNAIRE_CUSTOMER_FINANCING_ENABLED", "false").strip().lower() == "true"
CUSTOMER_FINANCING_PROVIDER_NAME = os.environ.get("GUNNAIRE_CUSTOMER_FINANCING_PROVIDER_NAME", "").strip()
CUSTOMER_FINANCING_APPLICATION_URL = os.environ.get("GUNNAIRE_CUSTOMER_FINANCING_APPLICATION_URL", "").strip()
CUSTOMER_ACCOUNTS_ENABLED = os.environ.get("GUNNAIRE_CUSTOMER_ACCOUNTS_ENABLED", "false").strip().lower() == "true"
CUSTOMER_ACCOUNTS_BASE_URL = os.environ.get("GUNNAIRE_CUSTOMER_ACCOUNTS_BASE_URL", "").strip().rstrip("/")
CUSTOMER_ACCOUNTS_RATE_LIMIT = int(os.environ.get("GUNNAIRE_CUSTOMER_ACCOUNTS_RATE_LIMIT", "5"))
CUSTOMER_ACCOUNTS_RATE_WINDOW_SECONDS = int(os.environ.get("GUNNAIRE_CUSTOMER_ACCOUNTS_RATE_WINDOW_SECONDS", "3600"))
CUSTOMER_ACCOUNTS_ATTEMPTS: dict[str, list[float]] = {}
CUSTOMER_ACCOUNTS_LOCK = threading.Lock()
CUSTOMER_ACCOUNTS_MAX_CLIENT_BUCKETS = 4096
EMAIL_PROVIDER_API_KEY = os.environ.get("GUNNAIRE_EMAIL_PROVIDER_API_KEY", "").strip()
EMAIL_FROM_ADDRESS = os.environ.get("GUNNAIRE_EMAIL_FROM_ADDRESS", "").strip()
CUSTOMER_FINANCING_MIN_AMOUNT = os.environ.get("GUNNAIRE_CUSTOMER_FINANCING_MIN_AMOUNT", "").strip()
CUSTOMER_FINANCING_MAX_AMOUNT = os.environ.get("GUNNAIRE_CUSTOMER_FINANCING_MAX_AMOUNT", "").strip()
MAX_DOCUMENT_BYTES = min(max(int(os.environ.get("GUNNAIRE_MAX_DOCUMENT_BYTES", str(12 * 1024 * 1024))), 1024), 25 * 1024 * 1024)
# Bound large verified buffers through response completion.
DOCUMENT_UPLOAD_SLOTS = threading.BoundedSemaphore(1)
DOCUMENT_UPLOAD_ALLOCATOR = document_allocation.AllocationLane("document-upload")
WORKSPACE_SOURCE_SLOTS = threading.BoundedSemaphore(1)
DOCUMENT_DOWNLOAD_SLOTS = threading.BoundedSemaphore(1)
ALLOWED_CORS_ORIGINS = {
    origin.strip().rstrip("/")
    for origin in os.environ.get("GUNNAIRE_ALLOWED_CORS_ORIGINS", "").split(",")
    if origin.strip()
}

if AUTH_MODE not in {"api-token", "google-id-token"}:
    raise RuntimeError("GUNNAIRE_BACKEND_AUTH_MODE must be api-token or google-id-token")

if QBO_ENVIRONMENT not in {"sandbox", "production"}:
    raise RuntimeError("GUNNAIRE_QBO_ENVIRONMENT must be sandbox or production")

if AUTH_MODE == "google-id-token":
    try:
        from google.auth.transport import requests as google_requests
        from google.oauth2 import id_token as google_id_token
    except ImportError as error:
        raise RuntimeError(
            "google-id-token mode requires google-auth; install Backend/requirements.txt"
        ) from error
    if not GOOGLE_CLIENT_ID:
        raise RuntimeError("GUNNAIRE_GOOGLE_CLIENT_ID is required in google-id-token mode")


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def normalize_email(value: str | None) -> str:
    return (value or "").strip().lower()


def is_valid_email(value: str) -> bool:
    """Apply conservative syntax checks without sending or disclosing an address."""
    if not value or len(value) > 254 or value.count("@") != 1:
        return False
    local_part, domain = value.rsplit("@", 1)
    if (
        not 1 <= len(local_part) <= 64
        or local_part.startswith(".")
        or local_part.endswith(".")
        or ".." in local_part
        or not re.fullmatch(r"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+", local_part)
    ):
        return False
    labels = domain.split(".")
    return len(labels) >= 2 and all(
        1 <= len(label) <= 63
        and re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?", label) is not None
        for label in labels
    )


def base64url_decode(value: str, *, maximum_bytes: int) -> bytes:
    if not value or len(value) > maximum_bytes * 2:
        raise ValueError("Invalid encoded value")
    padded = value + "=" * ((4 - len(value) % 4) % 4)
    try:
        decoded = base64.urlsafe_b64decode(padded.encode("ascii"))
    except (ValueError, UnicodeEncodeError) as error:
        raise ValueError("Invalid encoded value") from error
    if len(decoded) > maximum_bytes:
        raise ValueError("Encoded value is too large")
    return decoded


def base64url_encode(value: bytes) -> str:
    return base64.urlsafe_b64encode(value).decode("ascii").rstrip("=")


def decode_jwt_json_segment(value: str, *, maximum_bytes: int) -> dict[str, object]:
    decoded = base64url_decode(value, maximum_bytes=maximum_bytes)
    try:
        payload = json.loads(decoded.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError("Invalid token JSON") from error
    if not isinstance(payload, dict):
        raise ValueError("Invalid token JSON")
    return payload


@maintenance.operational
def apple_public_key(kid: str, *, force_refresh: bool = False) -> rsa.RSAPublicKey:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,100}", kid):
        raise ValueError("Invalid Apple key identifier")
    now = time.monotonic()
    with APPLE_JWKS_LOCK:
        cached_keys = APPLE_JWKS_CACHE.get("keys")
        expires_at = APPLE_JWKS_CACHE.get("expires_at")
        if (
            not force_refresh
            and isinstance(cached_keys, dict)
            and isinstance(expires_at, (int, float))
            and expires_at > now
            and kid in cached_keys
            and isinstance(cached_keys[kid], rsa.RSAPublicKey)
        ):
            return cached_keys[kid]

        request = urllib.request.Request(
            APPLE_JWKS_URL,
            headers={"Accept": "application/json", "User-Agent": "GunnAireOpsBackend/1.0"},
        )
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                raw = response.read(64 * 1024 + 1)
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            if isinstance(error, urllib.error.HTTPError):
                error.close()
            raise ValueError("Apple signing keys are unavailable") from error
        if len(raw) > 64 * 1024:
            raise ValueError("Apple signing-key response is too large")
        try:
            jwks = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise ValueError("Invalid Apple signing-key response") from error
        records = jwks.get("keys") if isinstance(jwks, dict) else None
        if not isinstance(records, list):
            raise ValueError("Invalid Apple signing-key response")

        parsed_keys: dict[str, rsa.RSAPublicKey] = {}
        for record in records:
            if not isinstance(record, dict) or record.get("kty") != "RSA" or record.get("alg") != "RS256":
                continue
            record_kid = record.get("kid")
            modulus = record.get("n")
            exponent = record.get("e")
            if not isinstance(record_kid, str) or not isinstance(modulus, str) or not isinstance(exponent, str):
                continue
            try:
                modulus_number = int.from_bytes(base64url_decode(modulus, maximum_bytes=1024), "big")
                exponent_number = int.from_bytes(base64url_decode(exponent, maximum_bytes=16), "big")
                parsed_keys[record_kid] = rsa.RSAPublicNumbers(exponent_number, modulus_number).public_key()
            except (ValueError, TypeError):
                continue
        if not parsed_keys:
            raise ValueError("Apple signing keys are unavailable")
        APPLE_JWKS_CACHE["keys"] = parsed_keys
        APPLE_JWKS_CACHE["expires_at"] = now + APPLE_JWKS_CACHE_SECONDS
        key = parsed_keys.get(kid)
        if key is None:
            raise ValueError("Apple signing key not found")
        return key


def verify_apple_signed_jwt(token: str) -> dict[str, object]:
    """Verify one bounded Apple RS256 JWS and return its untrusted claims only after signature success."""
    if not 100 <= len(token) <= 16 * 1024:
        raise ValueError("Invalid Apple signed token")
    segments = token.split(".")
    if len(segments) != 3:
        raise ValueError("Invalid Apple signed token")
    header = decode_jwt_json_segment(segments[0], maximum_bytes=4096)
    claims = decode_jwt_json_segment(segments[1], maximum_bytes=12 * 1024)
    if header.get("alg") != "RS256" or not isinstance(header.get("kid"), str):
        raise ValueError("Invalid Apple signed token")
    signing_key = apple_public_key(str(header["kid"]))
    signature = base64url_decode(segments[2], maximum_bytes=1024)
    try:
        signing_key.verify(
            signature,
            f"{segments[0]}.{segments[1]}".encode("ascii"),
            padding.PKCS1v15(),
            hashes.SHA256(),
        )
    except (InvalidSignature, ValueError, UnicodeEncodeError) as error:
        raise ValueError("Invalid Apple signed token") from error
    return claims


def apple_audience_matches(audience: object) -> bool:
    return audience == APPLE_CLIENT_ID or (
        isinstance(audience, list) and APPLE_CLIENT_ID in audience
    )


def verify_apple_identity_token(identity_token: str, nonce: str) -> dict[str, object]:
    if not 16 <= len(nonce) <= 200:
        raise ValueError("Invalid Apple credential")
    try:
        claims = verify_apple_signed_jwt(identity_token)
    except ValueError as error:
        raise ValueError("Invalid Apple credential") from error

    now = datetime.now(timezone.utc).timestamp()
    issuer = claims.get("iss")
    audience = claims.get("aud")
    expiration = claims.get("exp")
    issued_at = claims.get("iat")
    token_nonce = claims.get("nonce")
    subject = claims.get("sub")
    email = normalize_email(claims.get("email") if isinstance(claims.get("email"), str) else None)
    verified_claim = claims.get("email_verified")
    email_verified = verified_claim is True or (
        isinstance(verified_claim, str) and verified_claim.casefold() == "true"
    )
    if (
        issuer != APPLE_ISSUER
        or not apple_audience_matches(audience)
        or not isinstance(expiration, (int, float))
        or expiration <= now
        or not isinstance(issued_at, (int, float))
        or issued_at > now + 300
        or not isinstance(token_nonce, str)
        or not hmac.compare_digest(token_nonce, nonce)
        or not isinstance(subject, str)
        or not 1 <= len(subject) <= 255
        or not email_verified
        or not is_valid_email(email)
    ):
        raise ValueError("Invalid Apple credential")
    return claims


def verify_apple_account_notification(
    signed_payload: str,
    *,
    now: datetime | None = None,
) -> dict[str, object]:
    """Verify and normalize one Sign in with Apple account-lifecycle event."""
    try:
        claims = verify_apple_signed_jwt(signed_payload)
    except ValueError as error:
        raise ValueError("Invalid Apple account notification") from error
    checked_at = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)
    issuer = claims.get("iss")
    audience = claims.get("aud")
    issued_at = claims.get("iat")
    event_id = claims.get("jti")
    events = claims.get("events")
    if (
        issuer != APPLE_ISSUER
        or not apple_audience_matches(audience)
        or isinstance(issued_at, bool)
        or not isinstance(issued_at, (int, float))
        or issued_at < 0
        or issued_at > checked_at.timestamp() + 300
        or not isinstance(event_id, str)
        or not 1 <= len(event_id) <= 255
        or any(ord(character) < 33 or ord(character) > 126 for character in event_id)
        or not isinstance(events, dict)
    ):
        raise ValueError("Invalid Apple account notification")
    event_type = events.get("type")
    provider_subject = events.get("sub")
    event_time = events.get("event_time")
    if (
        event_type not in APPLE_ACCOUNT_EVENT_TYPES
        or not isinstance(provider_subject, str)
        or not 1 <= len(provider_subject) <= 255
        or any(ord(character) < 33 or ord(character) > 126 for character in provider_subject)
        or isinstance(event_time, bool)
        or not isinstance(event_time, (int, float))
        or event_time < 0
        or event_time > checked_at.timestamp() + 300
    ):
        raise ValueError("Invalid Apple account notification")
    if event_type in {"email-disabled", "email-enabled"}:
        email = normalize_email(events.get("email") if isinstance(events.get("email"), str) else None)
        private_email_claim = events.get("is_private_email")
        is_private_email = private_email_claim is True or (
            isinstance(private_email_claim, str) and private_email_claim.casefold() == "true"
        )
        if not is_valid_email(email) or not is_private_email:
            raise ValueError("Invalid Apple account notification")
    return {
        "id": event_id,
        "type": event_type,
        "providerSubject": provider_subject,
        "eventTime": datetime.fromtimestamp(float(event_time), timezone.utc).isoformat(),
    }


@maintenance.operational
def verify_google_identity_token(identity_token: str) -> dict[str, object]:
    """Verify one Google OIDC token before exchanging it for an app session."""
    if AUTH_MODE != "google-id-token" or not 100 <= len(identity_token) <= 16 * 1024:
        raise ValueError("Invalid Google credential")
    try:
        claims = google_id_token.verify_oauth2_token(
            identity_token,
            google_requests.Request(),
            GOOGLE_CLIENT_ID,
        )
    except Exception as error:
        raise ValueError("Invalid Google credential") from error
    if not isinstance(claims, dict):
        raise ValueError("Invalid Google credential")
    email = normalize_email(claims.get("email") if isinstance(claims.get("email"), str) else None)
    hosted_domain = normalize_email(claims.get("hd") if isinstance(claims.get("hd"), str) else None)
    subject = claims.get("sub")
    if (
        not is_valid_email(email)
        or not bool(claims.get("email_verified"))
        or hosted_domain != GOOGLE_ALLOWED_DOMAIN
        or not isinstance(subject, str)
        or not 1 <= len(subject) <= 255
    ):
        raise ValueError("Invalid Google credential")
    return claims


def app_session_token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def create_app_session(email: str, provider: str, provider_subject: str) -> tuple[str, str]:
    token = secrets.token_urlsafe(48)
    created_at = datetime.now(timezone.utc)
    expires_at = created_at + timedelta(days=APP_SESSION_DAYS)
    with db() as connection:
        connection.execute(
            "DELETE FROM auth_sessions WHERE expires_at <= ? OR revoked_at IS NOT NULL",
            (created_at.isoformat(),),
        )
        connection.execute(
            """
            INSERT INTO auth_sessions(
                id, token_hash, email, provider, provider_subject,
                created_at, expires_at, last_used_at, revoked_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)
            """,
            (
                str(uuid.uuid4()), app_session_token_hash(token), email, provider,
                provider_subject, created_at.isoformat(), expires_at.isoformat(), created_at.isoformat(),
            ),
        )
    return token, expires_at.isoformat()


def link_apple_identity(email: str, provider_subject: str) -> bool:
    """Persist Apple's stable subject only when it remains bound to one approved business user."""
    normalized_email = normalize_email(email)
    if (
        not is_valid_email(normalized_email)
        or not 1 <= len(provider_subject) <= 255
        or any(ord(character) < 33 or ord(character) > 126 for character in provider_subject)
    ):
        return False
    now = utc_now()
    with db() as connection:
        existing = connection.execute(
            "SELECT email FROM apple_identities WHERE provider_subject = ?",
            (provider_subject,),
        ).fetchone()
        if existing is not None and normalize_email(str(existing["email"])) != normalized_email:
            return False
        connection.execute(
            """
            INSERT INTO apple_identities(
                provider_subject, email, credential_state, relay_enabled,
                created_at, updated_at, last_event_at
            ) VALUES (?, ?, 'authorized', NULL, ?, ?, NULL)
            ON CONFLICT(provider_subject) DO UPDATE SET
                credential_state = 'authorized',
                updated_at = excluded.updated_at
            """,
            (provider_subject, normalized_email, now, now),
        )
    return True


def normalize_text_recipient(value: str | None) -> str:
    raw_value = (value or "").strip()
    if not raw_value:
        return ""
    digits = "".join(character for character in raw_value if character.isdigit())
    if not 7 <= len(digits) <= 15:
        return ""
    return f"+{digits}" if raw_value.startswith("+") else digits


def safe_filename(value: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._ -]", "_", value.strip())
    return cleaned or "upload.bin"


def portal_token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def customer_accounts_origin() -> str | None:
    """Reuse the same fail-closed HTTPS-origin validation as the portal link feature."""
    return customer_portal_origin(CUSTOMER_ACCOUNTS_BASE_URL)


def notify_admins_of_customer_service_request(*, request_id: str, account_email: str) -> None:
    with db() as connection:
        admins = connection.execute("SELECT email FROM users WHERE role = 'Admin' AND is_active = 1").fetchall()
    for row in admins:
        try:
            queue_staff_push_event(
                event_key=f"customer-service-request:{request_id}",
                recipient_email=row["email"],
                category="customer-service-request",
                route="serviceRequestsQueue",
                record_id=request_id,
            )
        except ValueError:
            continue
        if EMAIL_PROVIDER_API_KEY and EMAIL_FROM_ADDRESS:
            transactional_email.send_transactional_email(
                api_key=EMAIL_PROVIDER_API_KEY,
                from_address=EMAIL_FROM_ADDRESS,
                to_address=row["email"],
                subject="New customer schedule request",
                text_body=(
                    f"A customer ({account_email}) submitted a schedule request from their GunnAire "
                    "account. Open GunnAire Ops to confirm a time or propose another."
                ),
            )


def customer_portal_origin(value: str | None = None) -> str | None:
    """Return one normalized HTTPS origin or fail closed on ambiguous URLs."""
    raw_value = (CUSTOMER_PORTAL_BASE_URL if value is None else value).strip()
    try:
        parsed = urlparse(raw_value)
        port = parsed.port
    except ValueError:
        return None
    if (
        parsed.scheme.lower() != "https"
        or not parsed.hostname
        or parsed.username is not None
        or parsed.password is not None
        or parsed.query
        or parsed.fragment
        or parsed.path not in {"", "/"}
    ):
        return None
    hostname = parsed.hostname.lower()
    hostname_labels = hostname.split(".")
    if not all(
        1 <= len(label) <= 63
        and re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?", label) is not None
        for label in hostname_labels
    ):
        return None
    try:
        host = f"[{hostname}]" if ":" in hostname else hostname
        return f"https://{host}{f':{port}' if port is not None else ''}"
    except ValueError:
        return None


def portal_url(token: str) -> str | None:
    origin = customer_portal_origin()
    return f"{origin}/portal/{token}" if origin is not None else None


def redact_capability_tokens(value: str) -> str:
    """Keep bearer-style portal secrets out of ordinary HTTP access logs."""
    # OAuth codes, states and returned scope/account hints must not enter logs.
    value = re.sub(r"(?i)(/api/google/oauth/callback)\?[^\s\"]*", r"\1?[REDACTED]", value)
    value = re.sub(r"(?i)(/account/verify)\?[^\s\"]*", r"\1?[REDACTED]", value)
    return re.sub(
        r"(?i)(/portal/)[A-Za-z0-9_-]{32,128}",
        r"\1[REDACTED]",
        value,
    )


def qbo_is_configured() -> bool:
    return bool(QBO_CLIENT_ID and QBO_CLIENT_SECRET and QBO_REDIRECT_URI)


def qbo_token_store() -> object | None:
    """Return the configured encryptor without ever logging its key or plaintext."""
    if not QBO_TOKEN_ENCRYPTION_KEY and not QBO_STORAGE_KEYRING:
        return None
    try:
        return storage_keyring.StorageKeyring("qbo", QBO_TOKEN_ENCRYPTION_KEY, QBO_STORAGE_KEYRING)
    except (ImportError, ValueError):
        return None


def qbo_ciphertext_revision(ciphertext: str) -> str:
    store = qbo_token_store()
    if store is None:
        raise ValueError("Storage revision unavailable")
    try:
        return store.revision_text(ciphertext)
    except Exception:
        raise ValueError("Storage revision unavailable") from None


def qbo_token_storage_is_configured() -> bool:
    return qbo_token_store() is not None


def encrypt_qbo_refresh_token(token: str) -> str:
    encryptor = qbo_token_store()
    if encryptor is None:
        raise RuntimeError("QuickBooks token encryption is not configured")
    return encryptor.encrypt_text(token)


def decrypt_qbo_refresh_token(ciphertext: str) -> str | None:
    encryptor = qbo_token_store()
    if encryptor is None:
        return None
    try:
        return encryptor.decrypt_text(ciphertext)
    except Exception:
        return None


def push_token_store() -> object | None:
    """Return the dedicated APNs-device-token encryptor without exposing its key."""
    if not PUSH_TOKEN_ENCRYPTION_KEY and not PUSH_STORAGE_KEYRING:
        return None
    try:
        return storage_keyring.StorageKeyring("push", PUSH_TOKEN_ENCRYPTION_KEY, PUSH_STORAGE_KEYRING)
    except (ImportError, ValueError):
        return None


def encrypt_push_device_token(token: str) -> str:
    encryptor = push_token_store()
    if encryptor is None:
        raise RuntimeError("Push token encryption is not configured")
    return encryptor.encrypt_text(token, "ascii")


def decrypt_push_device_token(ciphertext: str) -> str | None:
    encryptor = push_token_store()
    if encryptor is None:
        return None
    try:
        token = encryptor.decrypt_text(ciphertext, "ascii")
    except Exception:
        return None
    return token if re.fullmatch(r"[0-9a-f]{32,512}", token) and len(token) % 2 == 0 else None


def apns_signing_configuration(environment: str) -> tuple[str, str]:
    if environment == "production":
        key_id, private_key = APNS_PRODUCTION_KEY_ID, APNS_PRODUCTION_PRIVATE_KEY_BASE64
    elif environment == "development":
        key_id, private_key = APNS_SANDBOX_KEY_ID, APNS_SANDBOX_PRIVATE_KEY_BASE64
    else:
        raise ValueError("Invalid APNs environment")
    if key_id or private_key:
        if not key_id or not private_key:
            raise ValueError("Incomplete environment-specific APNs configuration")
        return key_id, private_key
    return APNS_KEY_ID, APNS_PRIVATE_KEY_BASE64


def apns_configuration_is_present() -> bool:
    try:
        signing_present = all(all(apns_signing_configuration(environment))
                              for environment in ("production", "development"))
    except ValueError:
        return False
    return bool(push_token_store() is not None and APNS_TEAM_ID and APNS_TOPIC and signing_present)


def apns_private_key(environment: str = "production") -> ec.EllipticCurvePrivateKey:
    key_id, configured_private_key = apns_signing_configuration(environment)
    if not re.fullmatch(r"[A-Za-z0-9]{10}", APNS_TEAM_ID):
        raise ValueError("Invalid APNs team identifier")
    if not re.fullmatch(r"[A-Za-z0-9]{10}", key_id):
        raise ValueError("Invalid APNs key identifier")
    if not re.fullmatch(r"[A-Za-z0-9.-]{3,255}", APNS_TOPIC):
        raise ValueError("Invalid APNs topic")
    if APNS_TOPIC != APPLE_CLIENT_ID:
        raise ValueError("APNs topic does not match the Apple app identifier")
    try:
        encoded = configured_private_key.encode("ascii")
        if len(encoded) > 32 * 1024:
            raise ValueError("APNs private key is too large")
        raw_key = base64.b64decode(encoded, validate=True)
        private_key = serialization.load_pem_private_key(raw_key, password=None)
    except (ValueError, TypeError, UnicodeEncodeError) as error:
        raise ValueError("Invalid APNs private key") from error
    if (
        not isinstance(private_key, ec.EllipticCurvePrivateKey)
        or not isinstance(private_key.curve, ec.SECP256R1)
    ):
        raise ValueError("APNs private key must use P-256")
    return private_key


def apns_configuration_fingerprint(environment: str = "production") -> str:
    key_id, configured_private_key = apns_signing_configuration(environment)
    return hashlib.sha256(
        f"{environment}:{APNS_TEAM_ID}:{key_id}:{APNS_TOPIC}:{configured_private_key}".encode("utf-8")
    ).hexdigest()


def clear_apns_authentication_token_cache(environment: str | None = None) -> None:
    with APNS_AUTH_TOKEN_LOCK:
        if environment is None:
            APNS_AUTH_TOKEN_CACHE.clear()
        else:
            APNS_AUTH_TOKEN_CACHE.pop(environment, None)


def apns_authentication_token(now: datetime | None = None, *, environment: str = "production",
                              force_refresh: bool = False) -> str:
    key_id, _ = apns_signing_configuration(environment)
    issued_at = int((now or datetime.now(timezone.utc)).timestamp())
    configuration_fingerprint = apns_configuration_fingerprint(environment)
    with APNS_AUTH_TOKEN_LOCK:
        cache = APNS_AUTH_TOKEN_CACHE.setdefault(environment, {})
        cached_token = cache.get("token")
        cached_issued_at = cache.get("issued_at")
        cached_fingerprint = cache.get("configuration_fingerprint")
        if (
            not force_refresh
            and isinstance(cached_token, str)
            and cached_token
            and isinstance(cached_issued_at, int)
            and 0 <= issued_at - cached_issued_at < APNS_AUTH_TOKEN_REFRESH_AGE_SECONDS
            and cached_fingerprint == configuration_fingerprint
        ):
            return cached_token

        header = base64url_encode(
            json.dumps(
                {"alg": "ES256", "kid": key_id},
                separators=(",", ":"),
                sort_keys=True,
            ).encode("utf-8")
        )
        claims = base64url_encode(
            json.dumps(
                {"iss": APNS_TEAM_ID, "iat": issued_at},
                separators=(",", ":"),
                sort_keys=True,
            ).encode("utf-8")
        )
        signing_input = f"{header}.{claims}".encode("ascii")
        signature_der = apns_private_key(environment).sign(signing_input, ec.ECDSA(hashes.SHA256()))
        signature_r, signature_s = utils.decode_dss_signature(signature_der)
        signature = signature_r.to_bytes(32, "big") + signature_s.to_bytes(32, "big")
        token = f"{header}.{claims}.{base64url_encode(signature)}"
        cache.update(
            {
                "configuration_fingerprint": configuration_fingerprint,
                "issued_at": issued_at,
                "token": token,
            }
        )
        return token


def apns_provider_dependency_is_available() -> bool:
    try:
        import httpx  # noqa: F401
        import h2  # noqa: F401
    except ImportError:
        return False
    return True


@maintenance.operational
def send_apns_request(
    *,
    device_token: str,
    environment: str,
    payload: dict[str, object],
    collapse_id: str,
) -> tuple[int, str | None, str | None]:
    """Send one privacy-minimized alert. The token and payload are never logged."""
    try:
        import httpx
    except ImportError:
        return HTTPStatus.SERVICE_UNAVAILABLE, "ProviderDependencyUnavailable", None
    host = "api.push.apple.com" if environment == "production" else "api.sandbox.push.apple.com"

    if environment not in ("production", "development"):
        raise ValueError("Invalid APNs environment")

    def post(force_refresh: bool = False):
        headers = {
            "authorization": f"bearer {apns_authentication_token(environment=environment, force_refresh=force_refresh)}",
            "apns-topic": APNS_TOPIC,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "apns-expiration": str(int(time.time()) + 24 * 60 * 60),
            "apns-collapse-id": collapse_id,
        }
        with httpx.Client(http2=True, timeout=10.0) as client:
            return client.post(
                f"https://{host}/3/device/{device_token}",
                headers=headers,
                json=payload,
            )

    def parse_response(response) -> tuple[int, str | None, str | None]:
        reason: str | None = None
        if response.content:
            try:
                response_payload = response.json()
                candidate = response_payload.get("reason") if isinstance(response_payload, dict) else None
                if isinstance(candidate, str) and re.fullmatch(r"[A-Za-z0-9]{1,80}", candidate):
                    reason = candidate
            except (ValueError, TypeError):
                reason = "MalformedProviderResponse"
        apns_id = response.headers.get("apns-id")
        if apns_id is not None and not re.fullmatch(r"[0-9a-fA-F-]{36}", apns_id):
            apns_id = None
        return response.status_code, reason, apns_id

    try:
        response = post()
        status_code, reason, apns_id = parse_response(response)
        if int(status_code) == HTTPStatus.FORBIDDEN and reason in APNS_PROVIDER_TOKEN_REFRESH_REASONS:
            clear_apns_authentication_token_cache(environment)
            response = post(force_refresh=True)
            status_code, reason, apns_id = parse_response(response)
    except Exception:
        return HTTPStatus.SERVICE_UNAVAILABLE, "ProviderConnectionFailed", None
    return status_code, reason, apns_id


@maintenance.operational
def qbo_request(form: dict[str, str], endpoint: str) -> tuple[int, dict[str, object]]:
    """Confidential QBO call. Never log the body because it can contain OAuth tokens."""
    if not qbo_is_configured():
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "QuickBooks bridge is not configured"}
    basic = base64.b64encode(f"{QBO_CLIENT_ID}:{QBO_CLIENT_SECRET}".encode("utf-8")).decode("ascii")
    request = urllib.request.Request(
        endpoint,
        data=urllib.parse.urlencode(form).encode("utf-8"),
        method="POST",
        headers={
            "Authorization": f"Basic {basic}",
            "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
            payload = json.loads(raw.decode("utf-8")) if raw else {}
            return response.status, payload if isinstance(payload, dict) else {}
    except urllib.error.HTTPError as error:
        # Do not expose Intuit's raw OAuth diagnostics; they may include sensitive context.
        error.close()
        return error.code, {"error": "QuickBooks rejected the OAuth request", "status": error.code}
    except (urllib.error.URLError, TimeoutError):
        return HTTPStatus.BAD_GATEWAY, {"error": "QuickBooks is unavailable"}


class QBOReadNoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Never forward a merchant bearer to a redirect destination.
        return None


@maintenance.operational
def qbo_payment_read_transport(request):
    if request.get_method() != "GET":
        raise payment_attempts.AttemptError("read_only", "Only provider verification reads are supported.", 400)
    try:
        parsed = urllib.parse.urlsplit(request.full_url)
        if parsed.scheme != "https" or parsed.hostname not in {
            "api.intuit.com", "sandbox.api.intuit.com",
            "quickbooks.api.intuit.com", "sandbox-quickbooks.api.intuit.com",
        } or parsed.username is not None or parsed.password is not None or parsed.fragment or parsed.port not in (None, 443):
            raise ValueError("unsupported provider origin")
        opener = urllib.request.build_opener(QBOReadNoRedirect())
        with opener.open(request, timeout=20) as response:
            raw = response.read(1024 * 1024 + 1)
            if len(raw) > 1024 * 1024:
                raise ValueError("oversized provider response")
            payload = json.loads(raw.decode("utf-8"))
            if not isinstance(payload, dict):
                raise ValueError("invalid provider response")
            return response.status, payload
    except (urllib.error.URLError, TimeoutError, ValueError, UnicodeDecodeError) as error:
        if isinstance(error, urllib.error.HTTPError):
            error.close()
        raise payment_attempts.AttemptError(
            "provider_unavailable", "The provider record could not be verified. No new payment was sent.", 502,
        ) from None


@maintenance.operational
def qbo_authorized_bearer(context, audit_actor="system:payment-verification"):
    environment = context["environment"]
    expected_grant = context["grant_fingerprint"]
    if environment not in ("sandbox", "production") or environment != QBO_ENVIRONMENT:
        raise payment_attempts.AttemptError("provider_changed", "The original QuickBooks environment is not available.")
    with QBO_PAYMENT_READ_LOCK:
        with db() as connection:
            current = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
        if current is None or payment_attempts.grant_fingerprint(current) != expected_grant or current["realm_id"] != context["realm_id"] or current["environment"] != environment:
            raise payment_attempts.AttemptError("grant_changed", "The QuickBooks connection changed before verification.")
        if current["client_id_fingerprint"] != hashlib.sha256(QBO_CLIENT_ID.encode()).hexdigest():
            raise payment_attempts.AttemptError("client_changed", "Reconnect QuickBooks using the configured provider credentials.")
        token = decrypt_qbo_refresh_token(current["refresh_token_ciphertext"])
        if not token:
            raise payment_attempts.AttemptError("connection_unavailable", "The QuickBooks authorization is unavailable.", 503)
        status, raw_token = qbo_request({"grant_type": "refresh_token", "refresh_token": token}, QBO_TOKEN_ENDPOINT)
        result = qbo_token_response(raw_token)
        if not 200 <= status < 300 or result is None or not result["accessToken"] or not result["refreshToken"]:
            raise payment_attempts.AttemptError("connection_unavailable", "QuickBooks authorization could not be refreshed.", 502)
        encrypted = encrypt_qbo_refresh_token(result["refreshToken"])
        with db() as connection:
            changed = connection.execute(
                """UPDATE qbo_connections SET refresh_token_ciphertext=?, updated_at=?
                   WHERE id=1 AND realm_id=? AND environment=? AND client_id_fingerprint=?
                   AND authorized_at=? AND refresh_token_ciphertext=?""",
                (encrypted, utc_now(), current["realm_id"], current["environment"], current["client_id_fingerprint"],
                 current["authorized_at"], current["refresh_token_ciphertext"]),
            )
            if changed.rowcount != 1:
                raise payment_attempts.AttemptError("grant_changed", "The QuickBooks connection changed during verification.")
            record_audit_event(audit_actor, "refresh", "qbo-connection",
                               current["realm_id"], connection=connection)
        return result["accessToken"]


def read_payment_provider_record(context, category, record_id, *, kind="charge", rail="card", source_id=None, authorize=None):
    """Read from a fixed Intuit resource, using only the exact saved grant.

    This boundary does not send financial mutations. Its refresh is serialized
    within this process and compare-and-set against other grant writers. The
    journal reauthorizes the session after every read before accepting evidence.
    """
    payment_attempts.reference(record_id)
    payment_attempts.reference(context["realm_id"])
    if category not in ("invoice", "accounting", "transaction") or kind not in ("charge", "refund") or rail not in ("card", "ach"):
        raise payment_attempts.AttemptError("invalid_resource", "Unsupported provider verification resource.", 400)
    if category == "transaction" and kind == "refund":
        payment_attempts.reference(source_id)
    environment = context["environment"]
    if environment not in ("sandbox", "production") or environment != QBO_ENVIRONMENT:
        raise payment_attempts.AttemptError("provider_changed", "The original QuickBooks environment is not available.")
    expected_grant = context["grant_fingerprint"]
    if authorize is not None:
        authorize()
    bearer = qbo_authorized_bearer(context)
    if authorize is not None:
        authorize()
    if category in ("invoice", "accounting"):
        entity = "invoice" if category == "invoice" else ("payment" if kind == "charge" else "refundreceipt")
        base = "https://sandbox-quickbooks.api.intuit.com" if environment == "sandbox" else "https://quickbooks.api.intuit.com"
        path = "/v3/company/" + urllib.parse.quote(context["realm_id"], safe="") + "/" + entity + "/" + urllib.parse.quote(record_id, safe="")
        url = base + path + "?minorversion=75"
        envelope = {"invoice": "Invoice", "payment": "Payment", "refundreceipt": "RefundReceipt"}[entity]
    elif category == "transaction" and kind in ("charge", "refund") and rail in ("card", "ach"):
        base = "https://sandbox.api.intuit.com" if environment == "sandbox" else "https://api.intuit.com"
        path = "/quickbooks/v4/payments/" + ("charges" if rail == "card" else "echecks")
        if kind == "refund":
            payment_attempts.reference(source_id)
            path += "/" + urllib.parse.quote(source_id, safe="") + "/refunds"
        url = base + path + "/" + urllib.parse.quote(record_id, safe="")
        envelope = None
    else:
        raise payment_attempts.AttemptError("invalid_resource", "Unsupported provider verification resource.", 400)
    request = urllib.request.Request(url, method="GET", headers={"Authorization": "Bearer " + bearer, "Accept": "application/json"})
    if authorize is not None:
        authorize()
    status, payload = qbo_payment_read_transport(request)
    if authorize is not None:
        authorize()
    if not 200 <= status < 300:
        raise payment_attempts.AttemptError("provider_unavailable", "The provider record could not be verified.", 502)
    with db() as connection:
        latest = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
    if latest is None or payment_attempts.grant_fingerprint(latest) != expected_grant:
        raise payment_attempts.AttemptError("grant_changed", "The QuickBooks connection changed during the provider read.")
    value = payload.get(envelope) if envelope else payload
    if not isinstance(value, dict):
        raise payment_attempts.AttemptError("provider_unconfirmed", "The provider record was incomplete.")
    return value


@maintenance.operational
def qbo_catalog_transport(request):
    """Bounded fixed-resource transport, no redirect or arbitrary accounting proxy."""
    try:
        parsed = urllib.parse.urlsplit(request.full_url)
        if (parsed.scheme != "https" or parsed.hostname not in
            {"quickbooks.api.intuit.com", "sandbox-quickbooks.api.intuit.com"}
            or parsed.username is not None or parsed.password is not None
            or parsed.port not in (None, 443) or parsed.fragment):
            raise ValueError("unsupported origin")
        if not re.fullmatch(r"/v3/company/[A-Za-z0-9._:-]+/(?:query|item(?:/[A-Za-z0-9._:-]+)?|(?:vendor|account)/[A-Za-z0-9._:-]+)", parsed.path):
            raise ValueError("unsupported resource")
        if request.get_method() not in ("GET", "POST") or (request.get_method() == "POST" and not parsed.path.endswith("/item")):
            raise ValueError("unsupported method")
        with urllib.request.build_opener(QBOReadNoRedirect()).open(request, timeout=20) as response:
            raw = response.read(1024 * 1024 + 1)
            if len(raw) > 1024 * 1024:
                raise ValueError("oversized response")
            payload = json.loads(raw.decode("utf-8"))
            if not isinstance(payload, dict) or not 200 <= response.status < 300:
                raise ValueError("unconfirmed response")
            return payload
    except (urllib.error.URLError, TimeoutError, ValueError, UnicodeDecodeError) as error:
        if isinstance(error, urllib.error.HTTPError):
            error.close()
        raise payment_attempts.AttemptError(
            "provider_unavailable", "QuickBooks could not confirm the catalog request. Review the original attempt before retrying.", 502,
        ) from None


class CatalogQBOProvider:
    def __init__(self, context, authorize):
        self.context, self.authorize, self.bearer = context, authorize, None

    def request(self, resource, query=None, item=None, before_send=None):
        self.authorize()
        if self.bearer is None:
            self.bearer = qbo_authorized_bearer(self.context, "system:catalog-publication")
        self.authorize()
        origin = "https://sandbox-quickbooks.api.intuit.com" if self.context["environment"] == "sandbox" else "https://quickbooks.api.intuit.com"
        url = origin + "/v3/company/" + urllib.parse.quote(self.context["realm_id"], safe="") + "/" + resource
        url += "?" + urllib.parse.urlencode({"minorversion": "75", **(query or {})})
        request = urllib.request.Request(
            url, method="POST" if item is not None else "GET",
            data=catalog_publications.canonical(item).encode() if item is not None else None,
            headers={"Authorization": "Bearer " + self.bearer, "Accept": "application/json", "Content-Type": "application/json"},
        )
        if item is not None:
            if resource != "item" or before_send is None:
                raise payment_attempts.AttemptError("invalid_resource", "Unsupported catalog publication.", 400)
            # Last operation before network dispatch: atomically reauthorize and
            # consume the one-time permit. Refresh failures cannot consume it.
            before_send()
        result = qbo_catalog_transport(request)
        self.authorize()
        return result

    def read(self, entity, identifier):
        if entity not in ("item", "vendor", "account"):
            raise payment_attempts.AttemptError("invalid_resource", "Unsupported catalog read.", 400)
        payment_attempts.reference(identifier)
        result = self.request(entity + "/" + urllib.parse.quote(identifier, safe="")).get(entity.title())
        if not isinstance(result, dict):
            raise payment_attempts.AttemptError("provider_unconfirmed", "QuickBooks returned incomplete catalog evidence.")
        return result

    def items(self):
        predicate = " FROM Item WHERE Active IN (true, false)"
        def count():
            result = self.request("query", {"query": "SELECT COUNT(*)" + predicate}).get("QueryResponse")
            value = result.get("totalCount") if isinstance(result, dict) else None
            if type(value) is not int or not 0 <= value <= 100000:
                raise payment_attempts.AttemptError("catalog_incomplete", "The complete QuickBooks catalog could not be counted.")
            return value
        expected = count()
        items, identities = [], set()
        for start in range(1, expected + 1, 1000):
            query = "SELECT *" + predicate + " ORDERBY Name STARTPOSITION " + str(start) + " MAXRESULTS 1000"
            page = self.request("query", {"query": query}).get("QueryResponse")
            values = page.get("Item") if isinstance(page, dict) else None
            size = min(1000, expected - start + 1)
            if (not isinstance(values, list) or len(values) != size
                or page.get("startPosition", start) != start or page.get("maxResults", size) != size):
                raise payment_attempts.AttemptError("catalog_incomplete", "QuickBooks catalog pages changed or were incomplete. Refresh before publishing.")
            for value in values:
                identifier = value.get("Id") if isinstance(value, dict) else None
                payment_attempts.reference(identifier)
                if identifier in identities:
                    raise payment_attempts.AttemptError("catalog_incomplete", "QuickBooks repeated an item across catalog pages.")
                identities.add(identifier)
                items.append(value)
        if count() != expected:
            raise payment_attempts.AttemptError("catalog_incomplete", "The QuickBooks catalog changed during comparison. Refresh before publishing.")
        return items

    def write(self, item, request_id, before_send):
        if not isinstance(request_id, str) or not re.fullmatch(r"[A-Za-z0-9-]{1,50}", request_id):
            raise payment_attempts.AttemptError("invalid_request", "The catalog request identity is invalid.", 400)
        query = {"requestid": request_id}
        if "Id" in item:
            query["include"] = "donotupdateaccountontxns"
        result = self.request("item", query, item, before_send).get("Item")
        if not isinstance(result, dict):
            raise payment_attempts.AttemptError("provider_unconfirmed", "QuickBooks returned incomplete publication evidence.")
        return result


def encrypt_catalog_payload(raw):
    encryptor = qbo_token_store()
    if encryptor is None:
        raise RuntimeError("Catalog encryption is not configured")
    return encryptor.encrypt_text(raw)


@maintenance.operational
def qbo_customer_transport(request):
    """Customer-only fixed-origin transport. No send-email or delete route."""
    try:
        parsed = urllib.parse.urlsplit(request.full_url)
        if (parsed.scheme != "https" or parsed.hostname not in
            {"quickbooks.api.intuit.com", "sandbox-quickbooks.api.intuit.com"}
            or parsed.username is not None or parsed.password is not None
            or parsed.port not in (None, 443) or parsed.fragment):
            raise ValueError("unsupported origin")
        if not re.fullmatch(r"/v3/company/[A-Za-z0-9._:-]+/(?:query|customer(?:/[A-Za-z0-9._:-]+)?)", parsed.path):
            raise ValueError("unsupported resource")
        if request.get_method() not in ("GET", "POST") or (request.get_method() == "POST" and not parsed.path.endswith("/customer")):
            raise ValueError("unsupported method")
        with urllib.request.build_opener(QBOReadNoRedirect()).open(request, timeout=20) as response:
            raw = response.read(1024 * 1024 + 1)
            if len(raw) > 1024 * 1024:
                raise ValueError("oversized response")
            payload = json.loads(raw.decode("utf-8"))
            if not isinstance(payload, dict) or not 200 <= response.status < 300:
                raise ValueError("unconfirmed response")
            return payload
    except (urllib.error.URLError, TimeoutError, ValueError, UnicodeDecodeError) as error:
        if isinstance(error, urllib.error.HTTPError):
            error.close()
        raise payment_attempts.AttemptError("provider_unavailable",
            "QuickBooks could not confirm the customer request. Review the original attempt before retrying.", 502) from None


class CustomerQBOProvider:
    def __init__(self, context, authorize):
        self.context, self.authorize, self.bearer = context, authorize, None

    def request(self, resource, query=None, customer=None, before_send=None):
        if not re.fullmatch(r"query|customer(?:/[A-Za-z0-9._:-]+)?", resource):
            raise customer_publications.failure("invalid_resource", "Unsupported customer operation.", 400)
        if customer is not None and (resource != "customer" or before_send is None):
            raise customer_publications.failure("invalid_resource", "Unsupported customer publication.", 400)
        payment_attempts.reference(self.context["realm_id"])
        if self.context["environment"] not in ("sandbox", "production"):
            raise customer_publications.failure("invalid_resource", "Unsupported QuickBooks environment.", 400)
        self.authorize()
        if self.bearer is None:
            self.bearer = qbo_authorized_bearer(self.context, "system:customer-publication")
        self.authorize()
        origin = "https://sandbox-quickbooks.api.intuit.com" if self.context["environment"] == "sandbox" else "https://quickbooks.api.intuit.com"
        url = origin + "/v3/company/" + urllib.parse.quote(self.context["realm_id"], safe="") + "/" + resource
        url += "?" + urllib.parse.urlencode({"minorversion": "75", **(query or {})})
        request = urllib.request.Request(url, method="POST" if customer is not None else "GET",
            data=catalog_publications.canonical(customer).encode() if customer is not None else None,
            headers={"Authorization": "Bearer " + self.bearer, "Accept": "application/json", "Content-Type": "application/json"})
        if customer is not None:
            before_send()
        result = qbo_customer_transport(request)
        self.authorize()
        return result

    def read(self, identifier):
        payment_attempts.reference(identifier)
        return self.request("customer/" + identifier).get("Customer")

    def customers(self):
        predicate = " FROM Customer WHERE Active IN (true, false)"
        def count():
            result = self.request("query", {"query": "SELECT COUNT(*)" + predicate}).get("QueryResponse")
            value = result.get("totalCount") if isinstance(result, dict) else None
            if type(value) is not int or not 0 <= value <= 100000:
                raise customer_publications.failure("customers_incomplete", "The complete QuickBooks customer list could not be counted.")
            return value
        expected = count()
        customers, seen = [], set()
        for start in range(1, expected + 1, 1000):
            query = "SELECT *" + predicate + " ORDERBY DisplayName STARTPOSITION " + str(start) + " MAXRESULTS 1000"
            page = self.request("query", {"query": query}).get("QueryResponse")
            values = page.get("Customer") if isinstance(page, dict) else None
            size = min(1000, expected - start + 1)
            if (not isinstance(values, list) or len(values) != size or page.get("startPosition", start) != start
                    or page.get("maxResults", size) != size):
                raise customer_publications.failure("customers_incomplete", "QuickBooks customer pages changed or were incomplete.")
            for value in values:
                identifier = value.get("Id") if isinstance(value, dict) else None
                payment_attempts.reference(identifier)
                if identifier in seen:
                    raise customer_publications.failure("customers_incomplete", "QuickBooks repeated a customer across pages.")
                seen.add(identifier)
                customers.append(value)
        if count() != expected:
            raise customer_publications.failure("customers_incomplete", "The QuickBooks customer list changed during comparison.")
        return customers

    def write(self, customer, request_id, before_send):
        if not isinstance(request_id, str) or not re.fullmatch(r"ga-customer-[0-9a-f-]{36}", request_id):
            raise customer_publications.failure("invalid_request", "The customer request identity is invalid.", 400)
        identifier = payment_attempts.canonical_uuid(request_id.removeprefix("ga-customer-"))
        if not isinstance(customer, dict) or customer.get("Notes") != customer_publications.lineage(identifier):
            raise customer_publications.failure("invalid_request", "The customer lineage is invalid.", 400)
        validated = customer_publications.validate_customer({key: value for key, value in customer.items() if key != "Notes"})
        return self.request("customer", {"requestid": request_id},
                            {**validated, "Notes": customer["Notes"]}, before_send).get("Customer")

    def update(self, customer, before_send):
        """Contact details of one linked customer, at the version just read."""
        required = {"Id", "SyncToken", "sparse"}
        contact = {"DisplayName", "PrimaryPhone", "PrimaryEmailAddr", "BillAddr"}
        if (not isinstance(customer, dict) or not required < set(customer) or set(customer) - required - contact
                or customer["sparse"] is not True):
            raise customer_publications.failure("invalid_request", "Use a reviewed customer contact update.", 400)
        payment_attempts.reference(customer["Id"])
        payment_attempts.reference(customer["SyncToken"])
        return self.request("customer", None, customer, before_send).get("Customer")


def decrypt_catalog_payload(ciphertext):
    encryptor = qbo_token_store()
    if encryptor is None:
        return None
    try:
        return encryptor.decrypt_text(ciphertext)
    except Exception:
        return None



def qbo_token_response(payload: dict[str, object]) -> dict[str, object] | None:
    access_token = payload.get("access_token")
    refresh_token = payload.get("refresh_token")
    expires_in = payload.get("expires_in")
    if not isinstance(access_token, str) or not isinstance(refresh_token, str):
        return None
    if not isinstance(expires_in, (int, float)):
        return None
    return {"accessToken": access_token, "refreshToken": refresh_token, "expiresIn": expires_in}


def qbo_client_token_response(payload: dict[str, object]) -> dict[str, object] | None:
    """Return only the short-lived access credential to an authenticated app."""
    token_response = qbo_token_response(payload)
    if token_response is None:
        return None
    return {
        "accessToken": token_response["accessToken"],
        "expiresIn": token_response["expiresIn"],
    }


def qbo_connection_matches(row: sqlite3.Row, realm_id: str, environment: str) -> bool:
    """Bind every access-token refresh to the same company and Intuit environment."""
    return row["realm_id"] == realm_id and row["environment"] == environment


QBO_WEBHOOK_TYPE_PATTERN = re.compile(
    r"^qbo\.([a-z0-9-]{1,64})\.(created|updated|deleted|voided|merged|activated|deactivated)\.v1$"
)


def verify_qbo_webhook_signature(payload: bytes, signature: str | None) -> bool:
    """Verify Intuit's base64 HMAC-SHA256 signature over the exact raw body."""
    if not QBO_WEBHOOK_VERIFIER_TOKEN or not signature:
        return False
    expected = base64.b64encode(
        hmac.new(
            QBO_WEBHOOK_VERIFIER_TOKEN.encode("utf-8"),
            payload,
            hashlib.sha256,
        ).digest()
    ).decode("ascii")
    return hmac.compare_digest(expected, signature.strip())


def parse_qbo_cloudevents(payload: bytes) -> list[dict[str, object]]:
    """Retain reconciliation identifiers, never arbitrary webhook customer data."""
    decoded = qbo_change_capture.strict_json(payload.decode("utf-8"))
    if not isinstance(decoded, list) or not 1 <= len(decoded) <= 200:
        raise ValueError("QuickBooks webhook must contain 1 to 200 CloudEvents")

    records: list[dict[str, object]] = []
    for event in decoded:
        if not isinstance(event, dict) or event.get("specversion") != "1.0":
            raise ValueError("Unsupported QuickBooks webhook format")
        if not all(isinstance(event.get(key), str) for key in ("id", "type", "intuitentityid", "intuitaccountid", "time")):
            raise ValueError("Invalid QuickBooks event identifiers")
        event_id = str(event.get("id") or "").strip()
        event_type = str(event.get("type") or "").strip().lower()
        entity_id = str(event.get("intuitentityid") or "").strip()
        realm_id = str(event.get("intuitaccountid") or "").strip()
        occurred_at = str(event.get("time") or "").strip()
        type_match = QBO_WEBHOOK_TYPE_PATTERN.fullmatch(event_type)
        if not re.fullmatch(r"[A-Za-z0-9._:-]{1,200}", event_id):
            raise ValueError("Invalid QuickBooks event ID")
        if type_match is None or not re.fullmatch(r"[A-Za-z0-9._:-]{1,200}", entity_id):
            raise ValueError("Invalid QuickBooks entity event")
        if not re.fullmatch(r"[0-9]{1,32}", realm_id):
            raise ValueError("Invalid QuickBooks realm")
        try:
            occurred = datetime.fromisoformat(occurred_at.replace("Z", "+00:00"))
        except ValueError as error:
            raise ValueError("Invalid QuickBooks event time") from error
        if occurred.tzinfo is None:
            raise ValueError("QuickBooks event time must include a timezone")
        metadata = event.get("data", {})
        if not isinstance(metadata, dict):
            raise ValueError("Invalid QuickBooks event metadata")
        deleted_id = metadata.get("deletedid")
        if deleted_id is not None and (not isinstance(deleted_id, str)
                or not re.fullmatch(r"[A-Za-z0-9._:-]{1,200}", deleted_id)
                or type_match.group(2) != "merged" or deleted_id == entity_id):
            raise ValueError("Invalid QuickBooks merge identity")
        alternatives = metadata.get("alternative_ids", [])
        if not isinstance(alternatives, list) or len(alternatives) > 20:
            raise ValueError("Invalid QuickBooks alternative identifiers")
        normalized_alternatives = []
        for alternative in alternatives:
            if (not isinstance(alternative, dict) or set(alternative) != {"id", "namespace"}
                    or not all(isinstance(alternative[key], str) and
                               re.fullmatch(r"[A-Za-z0-9._:-]{1,200}", alternative[key]) for key in ("id", "namespace"))):
                raise ValueError("Invalid QuickBooks alternative identifier")
            if alternative not in normalized_alternatives:
                normalized_alternatives.append(alternative)
        records.append(
            {
                "eventID": event_id,
                "realmID": realm_id,
                "entityType": type_match.group(1),
                "entityID": entity_id,
                "operation": type_match.group(2),
                "occurredAt": occurred.astimezone(timezone.utc).isoformat(),
                "deletedEntityID": deleted_id,
                "alternativeIDs": normalized_alternatives,
            }
        )
    return records


def current_qbo_realm_id() -> str | None:
    context = current_qbo_connection_context()
    return context[0] if context is not None else None


def current_qbo_connection_context() -> tuple[str, str] | None:
    try:
        with db() as connection:
            row = connection.execute(
                "SELECT realm_id, environment FROM qbo_connections WHERE id = 1"
            ).fetchone()
    except sqlite3.Error:
        return None
    if row is None:
        return None
    return str(row["realm_id"]), str(row["environment"])


def qbo_configuration_text(payload: dict[str, object], key: str, *, maximum: int = 256) -> str:
    value = payload.get(key)
    if not isinstance(value, str):
        raise ValueError(f"Missing {key}")
    normalized = value.strip()
    if not normalized or len(normalized) > maximum or any(ord(character) < 32 for character in normalized):
        raise ValueError(f"Invalid {key}")
    return normalized


def qbo_configuration_reference(payload: dict[str, object], key: str) -> str:
    value = qbo_configuration_text(payload, key, maximum=128)
    if QBO_ACCOUNTING_REFERENCE_PATTERN.fullmatch(value) is None:
        raise ValueError(f"Invalid {key}")
    return value


def qbo_configuration_type(
    payload: dict[str, object],
    key: str,
    allowed: dict[str, str],
) -> str:
    value = qbo_configuration_text(payload, key, maximum=64)
    canonical = allowed.get(value.lower())
    if canonical is None:
        raise ValueError(f"Invalid {key}")
    return canonical


def validate_qbo_accounting_configuration(payload: dict[str, object]) -> dict[str, str]:
    """Validate realm-bound accounting defaults without accepting realm selection from a client."""
    if not isinstance(payload, dict):
        raise ValueError("Invalid QuickBooks accounting configuration")
    return {
        "defaultSalesItemRef": qbo_configuration_reference(payload, "defaultSalesItemRef"),
        "defaultSalesItemName": qbo_configuration_text(payload, "defaultSalesItemName"),
        "defaultSalesItemType": qbo_configuration_type(
            payload, "defaultSalesItemType", QBO_SALES_ITEM_TYPES
        ),
        "defaultIncomeAccountRef": qbo_configuration_reference(payload, "defaultIncomeAccountRef"),
        "defaultIncomeAccountName": qbo_configuration_text(payload, "defaultIncomeAccountName"),
        "defaultIncomeAccountType": qbo_configuration_type(
            payload, "defaultIncomeAccountType", QBO_INCOME_ACCOUNT_TYPES
        ),
        "defaultExpenseAccountRef": qbo_configuration_reference(payload, "defaultExpenseAccountRef"),
        "defaultExpenseAccountName": qbo_configuration_text(payload, "defaultExpenseAccountName"),
        "defaultExpenseAccountType": qbo_configuration_type(
            payload, "defaultExpenseAccountType", QBO_EXPENSE_ACCOUNT_TYPES
        ),
        "defaultAPAccountRef": qbo_configuration_reference(payload, "defaultAPAccountRef"),
        "defaultAPAccountName": qbo_configuration_text(payload, "defaultAPAccountName"),
        "defaultAPAccountType": qbo_configuration_type(
            payload, "defaultAPAccountType", QBO_AP_ACCOUNT_TYPES
        ),
        "defaultBankAccountRef": qbo_configuration_reference(payload, "defaultBankAccountRef"),
        "defaultBankAccountName": qbo_configuration_text(payload, "defaultBankAccountName"),
        "defaultBankAccountType": qbo_configuration_type(
            payload, "defaultBankAccountType", {"bank": "Bank"}
        ),
        "defaultCreditCardAccountRef": qbo_configuration_reference(payload, "defaultCreditCardAccountRef"),
        "defaultCreditCardAccountName": qbo_configuration_text(payload, "defaultCreditCardAccountName"),
        "defaultCreditCardAccountType": qbo_configuration_type(
            payload, "defaultCreditCardAccountType", {"credit card": "Credit Card"}
        ),
    }


def supplier_connector_records() -> list[dict[str, object]]:
    records: list[dict[str, object]] = []
    for kind, definition in SUPPLIER_CONNECTOR_DEFINITIONS.items():
        adapter = SUPPLIER_CONNECTOR_ADAPTERS.get(kind)
        active = adapter is not None and adapter.kind == kind
        records.append(
            {
                "contractVersion": SUPPLIER_CONNECTOR_CONTRACT_VERSION,
                "kind": kind,
                "displayName": definition["displayName"],
                "provider": definition["provider"],
                "status": "ready" if active else definition["statusWhenUnavailable"],
                "detail": (
                    "The approved server adapter is active; credentials remain server-side."
                    if active
                    else definition["detailWhenUnavailable"]
                ),
                "capabilities": list(definition["capabilities"]),
                "canSubmitOrders": active,
                "accessModel": definition["accessModel"],
                "integrationProtocol": definition["integrationProtocol"],
                "publicAPIDocumented": definition["publicAPIDocumented"],
                "onboardingRequirements": list(definition["onboardingRequirements"]),
                "publicDocumentationReviewedAt": definition["publicDocumentationReviewedAt"],
                "onboardingURL": definition["onboardingURL"],
            }
        )
    return records


def supplier_connector_text(
    payload: dict[str, object],
    key: str,
    *,
    maximum: int,
    required: bool = True,
) -> str | None:
    value = payload.get(key)
    if value is None and not required:
        return None
    if not isinstance(value, str):
        raise ValueError(f"Missing {key}")
    normalized = " ".join(value.strip().split())
    if not normalized:
        if required:
            raise ValueError(f"Missing {key}")
        return None
    if len(normalized) > maximum or any(ord(character) < 32 for character in normalized):
        raise ValueError(f"Invalid {key}")
    return normalized


def supplier_connector_amount(payload: dict[str, object], key: str, *, positive: bool = False) -> float:
    value = payload.get(key)
    minimum = 0.0001 if positive else 0.0
    if (
        isinstance(value, bool)
        or not isinstance(value, (int, float))
        or not minimum <= value <= 1_000_000
    ):
        raise ValueError(f"Invalid {key}")
    return float(value)


def supplier_connector_timestamp(value: object, key: str, *, required: bool = True) -> str | None:
    if value is None and not required:
        return None
    if not isinstance(value, str) or not value.strip() or len(value) > 64:
        raise ValueError(f"Invalid {key}")
    try:
        parsed = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError as error:
        raise ValueError(f"Invalid {key}") from error
    if parsed.tzinfo is None:
        raise ValueError(f"Invalid {key}")
    return parsed.astimezone(timezone.utc).isoformat()


def validate_supplier_order_request(payload: dict[str, object]) -> dict[str, object]:
    """Accept only a minimum, non-secret purchase-order snapshot from an Admin client."""
    if not isinstance(payload, dict):
        raise ValueError("Invalid supplier order")
    allowed_keys = {
        "contractVersion",
        "connectorKind",
        "purchaseOrderID",
        "purchaseOrderNumber",
        "serviceCallID",
        "vendorName",
        "lines",
        "expectedShippingCost",
        "currencyCode",
        "supplierLocation",
        "priceAvailabilityCheckedAt",
        "orderNotes",
    }
    if set(payload) - allowed_keys:
        raise ValueError("Supplier order contains unsupported fields")
    contract_version = payload.get("contractVersion")
    if isinstance(contract_version, bool) or contract_version != SUPPLIER_CONNECTOR_CONTRACT_VERSION:
        raise ValueError("Unsupported supplier connector contract version")
    connector_kind = supplier_connector_text(payload, "connectorKind", maximum=64)
    if connector_kind not in SUPPLIER_CONNECTOR_DEFINITIONS:
        raise ValueError("Unsupported supplier connector")
    purchase_order_id = supplier_connector_text(payload, "purchaseOrderID", maximum=36)
    try:
        purchase_order_id = str(uuid.UUID(purchase_order_id))
    except (ValueError, AttributeError) as error:
        raise ValueError("Invalid purchaseOrderID") from error
    service_call_id = supplier_connector_text(payload, "serviceCallID", maximum=36, required=False)
    if service_call_id is not None:
        try:
            service_call_id = str(uuid.UUID(service_call_id))
        except ValueError as error:
            raise ValueError("Invalid serviceCallID") from error
    currency_code = supplier_connector_text(payload, "currencyCode", maximum=3)
    if currency_code.upper() != "USD":
        raise ValueError("Only USD supplier orders are supported")
    raw_lines = payload.get("lines")
    if not isinstance(raw_lines, list) or not 1 <= len(raw_lines) <= 100:
        raise ValueError("Supplier order requires 1-100 lines")
    normalized_lines: list[dict[str, object]] = []
    seen_line_ids: set[str] = set()
    for raw_line in raw_lines:
        if not isinstance(raw_line, dict):
            raise ValueError("Invalid supplier order line")
        allowed_line_keys = {
            "lineID",
            "itemName",
            "internalSKU",
            "supplierPartNumber",
            "quantity",
            "expectedUnitCost",
        }
        if set(raw_line) - allowed_line_keys:
            raise ValueError("Supplier order line contains unsupported fields")
        line_id = supplier_connector_text(raw_line, "lineID", maximum=36)
        try:
            line_id = str(uuid.UUID(line_id))
        except (ValueError, AttributeError) as error:
            raise ValueError("Invalid supplier order lineID") from error
        if line_id in seen_line_ids:
            raise ValueError("Supplier order lineIDs must be unique")
        seen_line_ids.add(line_id)
        internal_sku = supplier_connector_text(raw_line, "internalSKU", maximum=120, required=False)
        supplier_part_number = supplier_connector_text(
            raw_line, "supplierPartNumber", maximum=120, required=False
        )
        if supplier_part_number is None and internal_sku is None:
            raise ValueError("Each supplier order line requires a supplier part number or internal SKU")
        normalized_lines.append(
            {
                "lineID": line_id,
                "itemName": supplier_connector_text(raw_line, "itemName", maximum=200),
                "internalSKU": internal_sku,
                "supplierPartNumber": supplier_part_number,
                "quantity": supplier_connector_amount(raw_line, "quantity", positive=True),
                "expectedUnitCost": supplier_connector_amount(raw_line, "expectedUnitCost"),
            }
        )
    normalized: dict[str, object] = {
        "contractVersion": SUPPLIER_CONNECTOR_CONTRACT_VERSION,
        "connectorKind": connector_kind,
        "purchaseOrderID": purchase_order_id,
        "purchaseOrderNumber": supplier_connector_text(payload, "purchaseOrderNumber", maximum=120),
        "serviceCallID": service_call_id,
        "vendorName": supplier_connector_text(payload, "vendorName", maximum=160),
        "lines": normalized_lines,
        "expectedShippingCost": supplier_connector_amount(payload, "expectedShippingCost"),
        "currencyCode": "USD",
        "supplierLocation": supplier_connector_text(payload, "supplierLocation", maximum=120, required=False),
        "priceAvailabilityCheckedAt": supplier_connector_timestamp(
            payload.get("priceAvailabilityCheckedAt"),
            "priceAvailabilityCheckedAt",
            required=False,
        ),
        "orderNotes": supplier_connector_text(payload, "orderNotes", maximum=500, required=False),
    }
    return normalized


def validate_supplier_order_acceptance(
    response: object,
    request: dict[str, object],
    *,
    actor_email: str,
    idempotency_key: str,
) -> dict[str, object]:
    """Normalize an adapter result without forwarding its raw response to a client or log."""
    if not isinstance(response, dict):
        raise SupplierConnectorFailure("invalid-adapter-response", "The supplier returned an invalid acknowledgement.", outcome_unknown=True)
    try:
        external_order_id = supplier_connector_text(response, "externalOrderID", maximum=200)
        reference = supplier_connector_text(response, "reference", maximum=120)
        supplier_location = supplier_connector_text(response, "supplierLocation", maximum=120, required=False)
        confirmed_shipping_cost = supplier_connector_amount(response, "confirmedShippingCost")
        currency_code = supplier_connector_text(response, "currencyCode", maximum=3)
        if currency_code.upper() != "USD":
            raise ValueError("Invalid currencyCode")
        confirmed_at = supplier_connector_timestamp(response.get("confirmedAt"), "confirmedAt")
        checked_at = supplier_connector_timestamp(
            response.get("priceAvailabilityCheckedAt"),
            "priceAvailabilityCheckedAt",
        )
        confirmed_date = datetime.fromisoformat(confirmed_at)
        checked_date = datetime.fromisoformat(checked_at)
        now = datetime.now(timezone.utc)
        if confirmed_date > now + timedelta(minutes=5):
            raise ValueError("Invalid confirmedAt")
        if checked_date > confirmed_date + timedelta(minutes=5) or confirmed_date - checked_date > timedelta(hours=24):
            raise ValueError("Invalid priceAvailabilityCheckedAt")
        request_lines = request.get("lines")
        response_lines = response.get("confirmedLines")
        if not isinstance(request_lines, list) or not isinstance(response_lines, list):
            raise ValueError("Invalid confirmedLines")
        if len(response_lines) != len(request_lines):
            raise ValueError("Invalid confirmedLines")
        request_lines_by_id = {
            str(line["lineID"]): line for line in request_lines if isinstance(line, dict)
        }
        confirmed_lines_by_id: dict[str, dict[str, object]] = {}
        for raw_line in response_lines:
            if not isinstance(raw_line, dict):
                raise ValueError("Invalid confirmed line")
            allowed_line_keys = {
                "lineID",
                "supplierPartNumber",
                "confirmedQuantity",
                "confirmedUnitCost",
            }
            if set(raw_line) - allowed_line_keys:
                raise ValueError("Confirmed line contains unsupported fields")
            line_id = supplier_connector_text(raw_line, "lineID", maximum=36)
            try:
                line_id = str(uuid.UUID(line_id))
            except (ValueError, AttributeError) as error:
                raise ValueError("Invalid confirmed lineID") from error
            if line_id in confirmed_lines_by_id or line_id not in request_lines_by_id:
                raise ValueError("Invalid confirmed lineID")
            expected_line = request_lines_by_id[line_id]
            confirmed_quantity = supplier_connector_amount(raw_line, "confirmedQuantity", positive=True)
            if abs(confirmed_quantity - float(expected_line["quantity"])) > 0.0001:
                raise ValueError("Confirmed quantity does not match the submitted order")
            supplier_part_number = supplier_connector_text(
                raw_line, "supplierPartNumber", maximum=120, required=False
            )
            expected_part_number = expected_line.get("supplierPartNumber")
            if (
                supplier_part_number is not None
                and isinstance(expected_part_number, str)
                and supplier_part_number.casefold() != expected_part_number.casefold()
            ):
                raise ValueError("Confirmed supplier part number does not match the submitted order")
            confirmed_lines_by_id[line_id] = {
                "lineID": line_id,
                "supplierPartNumber": supplier_part_number,
                "confirmedQuantity": confirmed_quantity,
                "confirmedUnitCost": supplier_connector_amount(raw_line, "confirmedUnitCost"),
            }
        if set(confirmed_lines_by_id) != set(request_lines_by_id):
            raise ValueError("Confirmed lines do not match the submitted order")
        confirmed_lines = [
            confirmed_lines_by_id[str(line["lineID"])] for line in request_lines
        ]
    except ValueError as error:
        raise SupplierConnectorFailure(
            "invalid-adapter-response",
            "The supplier acknowledgement is incomplete or cannot be reconciled safely.",
            outcome_unknown=True,
        ) from error
    return {
        "contractVersion": request["contractVersion"],
        "purchaseOrderID": request["purchaseOrderID"],
        "purchaseOrderNumber": request["purchaseOrderNumber"],
        "connectorKind": request["connectorKind"],
        "externalOrderID": external_order_id,
        "reference": reference,
        "supplierLocation": supplier_location,
        "confirmedLines": confirmed_lines,
        "confirmedShippingCost": confirmed_shipping_cost,
        "currencyCode": "USD",
        "confirmedByEmail": normalize_email(actor_email),
        "confirmedAt": confirmed_at,
        "priceAvailabilityCheckedAt": checked_at,
        "idempotencyKey": idempotency_key,
    }


@contextmanager
def db() -> Iterator[sqlite3.Connection]:
    """Commit or roll back each database scope, then release its connection."""
    if maintenance.database_read_only():
        connection = sqlite3.connect(DB_PATH.resolve().as_uri() + "?mode=ro", uri=True)
    else:
        DB_PATH.parent.mkdir(parents=True, exist_ok=True)
        connection = sqlite3.connect(DB_PATH)
    try:
        if maintenance.database_read_only():
            connection.execute("PRAGMA query_only=ON")
        connection.row_factory = sqlite3.Row
        with connection:
            yield connection
    finally:
        connection.close()


def path_is_within(path: Path, root: Path) -> bool:
    try:
        resolved_path = path.resolve()
        resolved_root = root.resolve()
    except OSError:
        return False
    return resolved_path == resolved_root or resolved_root in resolved_path.parents


def readiness_component(component_id: str, title: str, status: str, detail: str) -> dict[str, str]:
    return {"id": component_id, "title": title, "status": status, "detail": detail}


def database_readiness_component() -> dict[str, str]:
    try:
        with db() as connection:
            result = connection.execute("PRAGMA quick_check").fetchone()
            if result is None or str(result[0]).lower() != "ok":
                return readiness_component("database", "Database", "error", "SQLite integrity check did not pass.")
            connection.execute("BEGIN IMMEDIATE")
            connection.execute("ROLLBACK")
        return readiness_component("database", "Database", "ready", "SQLite is readable, writable, and internally consistent.")
    except sqlite3.Error:
        return readiness_component("database", "Database", "error", "SQLite is unavailable or not writable.")


def storage_readiness_component() -> dict[str, str]:
    try:
        STORAGE_ROOT.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(prefix=".gunnaire-readiness-", dir=STORAGE_ROOT, delete=True) as probe:
            probe.write(b"ready")
            probe.flush()
            os.fsync(probe.fileno())
        return readiness_component("storage", "Document Storage", "ready", "Shared document storage is readable and writable.")
    except OSError:
        return readiness_component("storage", "Document Storage", "error", "Shared document storage is unavailable or not writable.")


def persistent_data_readiness_component() -> dict[str, str]:
    configured = DATA_ROOT is not None and path_is_within(DB_PATH, DATA_ROOT) and path_is_within(STORAGE_ROOT, DATA_ROOT)
    if configured:
        return readiness_component("persistent-data", "Persistent Data", "ready", "Database and documents are rooted in the configured persistent data directory.")
    return readiness_component("persistent-data", "Persistent Data", "attention", "Configure one persistent data root for both the database and shared documents.")


def authentication_readiness_component() -> dict[str, str]:
    if AUTH_MODE == "google-id-token":
        if not APPLE_CLIENT_ID:
            return readiness_component("authentication", "Authentication", "error", "Configure the Sign in with Apple client identifier.")
        return readiness_component("authentication", "Authentication", "ready", "Google identity and verified Apple application sessions are active.")
    return readiness_component("authentication", "Authentication", "attention", "Shared API-token mode is for a physically controlled development server only.")


def customer_portal_readiness_component() -> dict[str, str]:
    if not CUSTOMER_PORTAL_ENABLED:
        return readiness_component(
            "customer-portal",
            "Customer Portal",
            "attention",
            "Customer portal links are disabled; complete public-route acceptance before enabling them.",
        )
    origin = customer_portal_origin()
    if origin is None:
        return readiness_component(
            "customer-portal",
            "Customer Portal",
            "error",
            "Configure one HTTPS origin with no credentials, path, query, or fragment.",
        )
    hostname = urlparse(origin).hostname or "configured host"
    return readiness_component(
        "customer-portal",
        "Customer Portal",
        "ready",
        f"Expiring capability links are restricted to HTTPS on {hostname}.",
    )


def customer_financing_readiness() -> dict[str, object]:
    """Return a non-sensitive, provider-hosted referral contract.

    GunnAire Ops never accepts applicant, credit, underwriting, or decision data
    through this boundary. The provider URL is static deployment configuration;
    the app does not append customer or estimate data to it.
    """
    result: dict[str, object] = {
        "contractVersion": CUSTOMER_FINANCING_CONTRACT_VERSION,
        "status": "disabled",
        "detail": "Customer financing is disabled until an approved provider and production application link are configured.",
        "providerName": None,
        "applicationURL": None,
        "minimumAmount": None,
        "maximumAmount": None,
        "providerHostedApplication": True,
        "canSubmitApplication": False,
    }
    if not CUSTOMER_FINANCING_ENABLED:
        return result

    provider_name = CUSTOMER_FINANCING_PROVIDER_NAME.strip()
    if (
        not provider_name
        or len(provider_name) > 80
        or any(ord(character) < 32 for character in provider_name)
    ):
        result.update(
            status="attention",
            detail="Configure an approved financing provider name of 80 characters or fewer.",
        )
        return result

    application_url = CUSTOMER_FINANCING_APPLICATION_URL.strip()
    try:
        parsed_url = urlparse(application_url)
        hostname = parsed_url.hostname
        has_credentials = parsed_url.username is not None or parsed_url.password is not None
    except ValueError:
        parsed_url = urlparse("")
        hostname = None
        has_credentials = True
    if (
        parsed_url.scheme.lower() != "https"
        or not hostname
        or has_credentials
        or bool(parsed_url.fragment)
        or any(character.isspace() for character in application_url)
    ):
        result.update(
            status="attention",
            detail="Configure one provider-hosted HTTPS application URL with no credentials or fragment.",
        )
        return result

    def configured_amount(raw_value: str) -> float | None:
        if not raw_value:
            return None
        try:
            value = float(raw_value)
        except ValueError as error:
            raise ValueError("Financing amount limits must be numeric") from error
        if not math.isfinite(value) or value < 0:
            raise ValueError("Financing amount limits must be finite and non-negative")
        return round(value, 2)

    try:
        minimum_amount = configured_amount(CUSTOMER_FINANCING_MIN_AMOUNT)
        maximum_amount = configured_amount(CUSTOMER_FINANCING_MAX_AMOUNT)
    except ValueError:
        result.update(
            status="attention",
            detail="Configure financing amount limits as finite, non-negative dollar values.",
        )
        return result
    if maximum_amount is not None and maximum_amount <= 0:
        result.update(
            status="attention",
            detail="The financing maximum amount must be greater than zero when configured.",
        )
        return result
    if minimum_amount is not None and maximum_amount is not None and minimum_amount > maximum_amount:
        result.update(
            status="attention",
            detail="The financing minimum amount cannot exceed the maximum amount.",
        )
        return result

    result.update(
        status="ready",
        detail=f"Provider-hosted applications are ready on {hostname}; GunnAire does not collect applicant or credit data.",
        providerName=provider_name,
        applicationURL=application_url,
        minimumAmount=minimum_amount,
        maximumAmount=maximum_amount,
    )
    return result


def customer_financing_readiness_component() -> dict[str, str]:
    readiness = customer_financing_readiness()
    status = "ready" if readiness["status"] == "ready" else "attention"
    return readiness_component(
        "customer-financing",
        "Customer Financing",
        status,
        str(readiness["detail"]),
    )


def quickbooks_readiness_component() -> dict[str, str]:
    if not qbo_is_configured() or not qbo_token_storage_is_configured():
        return readiness_component("quickbooks", "QuickBooks Bridge", "attention", "Configure Intuit credentials, redirect URI, and encrypted refresh-token storage.")
    try:
        with db() as connection:
            row = connection.execute(
                "SELECT realm_id, environment, refresh_token_ciphertext, client_id_fingerprint FROM qbo_connections WHERE id = 1"
            ).fetchone()
    except sqlite3.Error:
        return readiness_component("quickbooks", "QuickBooks Bridge", "error", "QuickBooks connection storage is unavailable.")
    if row is None:
        return readiness_component("quickbooks", "QuickBooks Bridge", "attention", "Bridge configuration is present; authorize the approved QuickBooks company realm.")
    expected_fingerprint = hashlib.sha256(QBO_CLIENT_ID.encode("utf-8")).hexdigest()
    if row["environment"] != QBO_ENVIRONMENT or row["client_id_fingerprint"] != expected_fingerprint:
        return readiness_component("quickbooks", "QuickBooks Bridge", "error", "Saved QuickBooks authorization does not match this client or environment.")
    if not decrypt_qbo_refresh_token(row["refresh_token_ciphertext"]):
        return readiness_component("quickbooks", "QuickBooks Bridge", "error", "Saved QuickBooks authorization cannot be decrypted; reconnect safely.")
    return readiness_component("quickbooks", "QuickBooks Bridge", "ready", f"Encrypted authorization is available for the {QBO_ENVIRONMENT} company realm.")


def quickbooks_accounting_configuration_readiness_component() -> dict[str, str]:
    context = current_qbo_connection_context()
    if context is None:
        return readiness_component(
            "quickbooks-accounting-config",
            "QuickBooks Accounting Mappings",
            "attention",
            "Authorize the approved QuickBooks company before choosing accounting mappings.",
        )
    realm_id, environment = context
    try:
        with db() as connection:
            row = connection.execute(
                "SELECT * FROM qbo_accounting_config WHERE realm_id = ? AND environment = ?",
                (realm_id, environment),
            ).fetchone()
    except sqlite3.Error:
        return readiness_component(
            "quickbooks-accounting-config",
            "QuickBooks Accounting Mappings",
            "error",
            "Realm-specific accounting mapping storage is unavailable.",
        )
    if row is None:
        return readiness_component(
            "quickbooks-accounting-config",
            "QuickBooks Accounting Mappings",
            "attention",
            "Choose the default sales item, income, expense, Accounts Payable, bank, and credit-card accounts in GunnAire Ops.",
        )
    try:
        validate_qbo_accounting_configuration(qbo_accounting_configuration_record(row))
    except ValueError:
        return readiness_component(
            "quickbooks-accounting-config",
            "QuickBooks Accounting Mappings",
            "attention",
            "Reopen Accounting Mappings and save every required provider-typed account, including Accounts Payable, for this QuickBooks company.",
        )
    return readiness_component(
        "quickbooks-accounting-config",
        "QuickBooks Accounting Mappings",
        "ready",
        f"Accounting defaults are bound to the authorized {environment} company realm.",
    )


def quickbooks_webhook_readiness_component() -> dict[str, str]:
    if not QBO_WEBHOOK_VERIFIER_TOKEN:
        return readiness_component(
            "quickbooks-webhooks",
            "QuickBooks Change Alerts",
            "attention",
            "Configure the Intuit webhook verifier token before accepting change notifications.",
        )
    realm_id = current_qbo_realm_id()
    if realm_id is None:
        return readiness_component(
            "quickbooks-webhooks",
            "QuickBooks Change Alerts",
            "attention",
            "Authorize the approved QuickBooks company before enabling its webhook subscription.",
        )
    try:
        with db() as connection:
            row = connection.execute(
                "SELECT received_at FROM qbo_webhook_events WHERE realm_id = ? ORDER BY received_at DESC LIMIT 1",
                (realm_id,),
            ).fetchone()
    except sqlite3.Error:
        return readiness_component(
            "quickbooks-webhooks",
            "QuickBooks Change Alerts",
            "error",
            "QuickBooks change-event storage is unavailable.",
        )
    if row is None:
        return readiness_component(
            "quickbooks-webhooks",
            "QuickBooks Change Alerts",
            "attention",
            "Receiver is configured; send and verify an Intuit test event before relying on change alerts.",
        )
    return readiness_component(
        "quickbooks-webhooks",
        "QuickBooks Change Alerts",
        "ready",
        "A signed event has been received for the authorized company realm.",
    )


def push_notification_readiness_component(now: datetime | None = None) -> dict[str, str]:
    checked_at = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)
    if not apns_configuration_is_present():
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "attention",
            "Configure encrypted device-token storage and the APNs team, key, private key, and topic.",
        )
    if push_token_store() is None:
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "The configured push-device encryption key is invalid.",
        )
    try:
        for environment in ("production", "development"):
            apns_private_key(environment)
    except ValueError:
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "The APNs signing configuration is invalid; replace it through the deployment secret manager.",
        )
    if not apns_provider_dependency_is_available():
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "The HTTP/2 APNs provider dependency is unavailable on this server.",
        )
    try:
        with db() as connection:
            active_devices = connection.execute(
                "SELECT token_ciphertext FROM push_devices WHERE deactivated_at IS NULL"
            ).fetchall()
            pending = connection.execute(
                """
                SELECT COUNT(*) AS total, MIN(created_at) AS oldest,
                       MAX(CASE WHEN last_error_code IN (
                           'ExpiredProviderToken', 'InvalidProviderToken', 'MissingProviderToken',
                           'Forbidden', 'BadEnvironmentKeyIdInToken', 'UnrelatedKeyIdInToken'
                       ) THEN 1 ELSE 0 END) AS credential_error
                FROM push_deliveries WHERE status = 'pending'
                """
            ).fetchone()
            recent_failures = connection.execute(
                """
                SELECT COUNT(*) AS total FROM push_deliveries
                WHERE status = 'failed' AND updated_at >= ?
                """,
                ((checked_at - timedelta(hours=24)).isoformat(),),
            ).fetchone()
    except sqlite3.Error:
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "Push registration or delivery storage is unavailable.",
        )
    if any(decrypt_push_device_token(str(row["token_ciphertext"])) is None for row in active_devices):
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "One or more active APNs device registrations cannot be decrypted.",
        )
    if pending is not None and bool(pending["credential_error"]):
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "error",
            "APNs rejected the provider credentials; queued staff alerts were retained for recovery.",
        )
    pending_total = int(pending["total"] or 0) if pending is not None else 0
    if pending_total and isinstance(pending["oldest"], str):
        try:
            oldest = datetime.fromisoformat(str(pending["oldest"]).replace("Z", "+00:00"))
            if oldest.tzinfo is not None and checked_at - oldest.astimezone(timezone.utc) > timedelta(minutes=30):
                return readiness_component(
                    "push-notifications",
                    "Staff Push Notifications",
                    "attention",
                    f"{pending_total} staff alert{'s are' if pending_total != 1 else ' is'} waiting more than 30 minutes for delivery.",
                )
        except ValueError:
            return readiness_component(
                "push-notifications",
                "Staff Push Notifications",
                "error",
                "A queued staff alert has invalid delivery timing metadata.",
            )
    failed_total = int(recent_failures["total"] or 0) if recent_failures is not None else 0
    if failed_total:
        return readiness_component(
            "push-notifications",
            "Staff Push Notifications",
            "attention",
            f"{failed_total} staff alert{'s need' if failed_total != 1 else ' needs'} review after a permanent APNs failure in the last 24 hours.",
        )
    active_total = len(active_devices)
    if pending_total:
        detail = f"APNs is configured for {active_total} active device{'s' if active_total != 1 else ''}; {pending_total} recent alert{'s are' if pending_total != 1 else ' is'} queued."
    elif active_total:
        detail = f"APNs is configured and {active_total} active device{'s are' if active_total != 1 else ' is'} registered."
    else:
        detail = "APNs is configured; staff can opt in from GunnAire Ops Settings."
    return readiness_component(
        "push-notifications",
        "Staff Push Notifications",
        "ready",
        detail,
    )


def verified_backup_record() -> tuple[str, datetime]:
    """The artifact ID and UTC verification time of the last manifest-verified backup.

    Raises ValueError (or an OSError/JSON error) when no usable record exists.
    """
    if not BACKUP_STATUS_PATH.is_file() or BACKUP_STATUS_PATH.stat().st_size > 64 * 1024:
        raise ValueError("missing backup status")
    payload = json.loads(BACKUP_STATUS_PATH.read_text(encoding="utf-8"))
    verified_at_raw = payload.get("verifiedAt") if isinstance(payload, dict) else None
    artifact_id = payload.get("artifactID") if isinstance(payload, dict) else None
    if not isinstance(verified_at_raw, str) or not isinstance(artifact_id, str):
        raise ValueError("invalid backup status")
    verified_at = datetime.fromisoformat(verified_at_raw.replace("Z", "+00:00"))
    if verified_at.tzinfo is None:
        raise ValueError("backup status lacks timezone")
    return artifact_id, verified_at.astimezone(timezone.utc)


def verified_backup_age_hours(now: datetime) -> float | None:
    """Hours since the last verified backup, or None when no valid record exists."""
    try:
        _, verified_at = verified_backup_record()
        return max((now - verified_at).total_seconds() / 3600, 0)
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        return None


def cited_backup_artifact_id() -> str | None:
    """The artifact readiness currently cites; retention never removes it."""
    try:
        artifact_id, _ = verified_backup_record()
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        return None
    return artifact_id


def backup_automation_note() -> str:
    """Readiness sentence about in-service automatic backups; never a path or filename."""
    if not BACKUP_AUTOMATION_ENABLED or BACKUP_DIRECTORY is None:
        return " Automatic in-service backups are off."
    note = (
        f" Automatic in-service backups run every {BACKUP_INTERVAL_HOURS} hours"
        f" and keep the newest {BACKUP_RETAIN_COUNT}."
    )
    try:
        if BACKUP_AUTOMATION_STATUS_PATH.is_file() and BACKUP_AUTOMATION_STATUS_PATH.stat().st_size <= 64 * 1024:
            payload = json.loads(BACKUP_AUTOMATION_STATUS_PATH.read_text(encoding="utf-8"))
            if isinstance(payload, dict) and payload.get("outcome") == "failed":
                attempted_at = payload.get("attemptedAt")
                error = payload.get("error")
                if isinstance(attempted_at, str) and isinstance(error, str):
                    note += f" The last automatic attempt failed at {attempted_at}: {error}."
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        pass
    return note


def backup_readiness_component(now: datetime | None = None) -> dict[str, str]:
    checked_at = now or datetime.now(timezone.utc)
    try:
        artifact_id, verified_at = verified_backup_record()
        age_hours = max((checked_at - verified_at).total_seconds() / 3600, 0)
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        return readiness_component(
            "backup",
            "Verified Backup",
            "attention",
            "No recent verified backup record is available; create and retain an off-host backup."
            + backup_automation_note(),
        )
    if age_hours > BACKUP_MAX_AGE_HOURS:
        return readiness_component(
            "backup",
            "Verified Backup",
            "attention",
            f"Latest verified backup is {age_hours:.1f} hours old; target is {BACKUP_MAX_AGE_HOURS} hours or less."
            + backup_automation_note(),
        )
    return readiness_component(
        "backup",
        "Verified Backup",
        "ready",
        f"Backup {artifact_id[:12]} was verified {age_hours:.1f} hours ago; retain a copy off-host."
        + backup_automation_note(),
    )


def backend_readiness_snapshot(now: datetime | None = None) -> dict[str, object]:
    if maintenance.enabled():
        with db() as connection:
            connection.execute("SELECT 1 FROM users LIMIT 1").fetchone()
        return {"maintenance": True, "status": "maintenance", "serviceVersion": SERVICE_VERSION,
                "localDatabaseRead": "ok", "writeChecks": "not_run",
                "providerChecks": "not_run", "releaseReady": False}
    components = [
        persistent_data_readiness_component(),
        database_readiness_component(),
        storage_readiness_component(),
        authentication_readiness_component(),
        customer_portal_readiness_component(),
        customer_financing_readiness_component(),
        quickbooks_readiness_component(),
        quickbooks_accounting_configuration_readiness_component(),
        quickbooks_webhook_readiness_component(),
        push_notification_readiness_component(now=now),
        backup_readiness_component(now=now),
    ]
    overall = "ready" if all(component["status"] == "ready" for component in components) else "attention"
    return {
        "status": overall,
        "serviceVersion": SERVICE_VERSION,
        "checkedAt": (now or datetime.now(timezone.utc)).isoformat(),
        "components": components,
    }


def ensure_column(connection: sqlite3.Connection, table: str, column: str, definition: str) -> None:
    """Forward-compatible SQLite migration for additive metadata columns."""
    existing = {row["name"] for row in connection.execute(f"PRAGMA table_info({table})")}
    if column not in existing:
        connection.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")


@maintenance.initialize
def initialize_database() -> None:
    with db() as connection:
        # A company is the durable backend database, not an email domain, QBO
        # realm, role, or a nonempty client cache. Backups retain this identity.
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS company_identity (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                company_id TEXT NOT NULL UNIQUE,
                created_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS cloudkit_workspace_bindings (
                container_id TEXT NOT NULL,
                environment TEXT NOT NULL CHECK (environment IN ('development', 'production')),
                replica_id TEXT NOT NULL UNIQUE,
                cloud_account_hash TEXT NOT NULL,
                approved_at TEXT NOT NULL,
                approved_by TEXT NOT NULL,
                PRIMARY KEY(container_id, environment)
            )
            """
        )
        if connection.execute("SELECT 1 FROM company_identity WHERE singleton = 1").fetchone() is None:
            has_staff_table = connection.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloudkit_staff_shares'").fetchone() is not None
            has_staff_history = has_staff_table and connection.execute("SELECT 1 FROM cloudkit_staff_shares LIMIT 1").fetchone() is not None
            if connection.execute("SELECT 1 FROM cloudkit_workspace_bindings LIMIT 1").fetchone() is not None or has_staff_history:
                raise sqlite3.DatabaseError("Approved CloudKit workspace has lost its company identity; restore the original database")
            connection.execute(
                "INSERT INTO company_identity(singleton, company_id, created_at) VALUES (1, ?, ?)",
                (str(uuid.uuid4()), utc_now()),
            )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS users (
                email TEXT PRIMARY KEY,
                role TEXT NOT NULL,
                is_active INTEGER NOT NULL DEFAULT 1,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS auth_sessions (
                id TEXT PRIMARY KEY,
                token_hash TEXT NOT NULL UNIQUE,
                email TEXT NOT NULL,
                provider TEXT NOT NULL,
                provider_subject TEXT NOT NULL,
                created_at TEXT NOT NULL,
                expires_at TEXT NOT NULL,
                last_used_at TEXT NOT NULL,
                revoked_at TEXT,
                FOREIGN KEY(email) REFERENCES users(email)
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS auth_sessions_active_token ON auth_sessions(token_hash, expires_at, revoked_at)"
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS apple_identities (
                provider_subject TEXT PRIMARY KEY,
                email TEXT NOT NULL,
                credential_state TEXT NOT NULL,
                relay_enabled INTEGER,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                last_event_at TEXT,
                FOREIGN KEY(email) REFERENCES users(email)
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS apple_identities_email ON apple_identities(email)"
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS apple_account_events (
                jti TEXT PRIMARY KEY,
                event_type TEXT NOT NULL,
                subject_hash TEXT NOT NULL,
                event_time TEXT NOT NULL,
                received_at TEXT NOT NULL,
                matched_email TEXT,
                sessions_revoked INTEGER NOT NULL DEFAULT 0,
                devices_deactivated INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS apple_account_events_received ON apple_account_events(received_at)"
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS push_devices (
                id TEXT PRIMARY KEY,
                installation_id TEXT NOT NULL UNIQUE,
                token_ciphertext TEXT NOT NULL,
                token_fingerprint TEXT NOT NULL UNIQUE,
                email TEXT NOT NULL,
                auth_session_id TEXT NOT NULL,
                platform TEXT NOT NULL,
                environment TEXT NOT NULL,
                bundle_id TEXT NOT NULL,
                app_version TEXT,
                app_build TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                deactivated_at TEXT,
                FOREIGN KEY(email) REFERENCES users(email),
                FOREIGN KEY(auth_session_id) REFERENCES auth_sessions(id)
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS push_devices_recipient_active ON push_devices(email, deactivated_at)"
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS push_devices_session_active ON push_devices(auth_session_id, deactivated_at)"
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS push_deliveries (
                id TEXT PRIMARY KEY,
                event_key TEXT NOT NULL,
                device_id TEXT NOT NULL,
                recipient_email TEXT NOT NULL,
                category TEXT NOT NULL,
                route TEXT NOT NULL,
                record_id TEXT NOT NULL,
                status TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                next_attempt_at TEXT NOT NULL,
                last_attempt_at TEXT,
                last_error_code TEXT,
                apns_id TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                sent_at TEXT,
                UNIQUE(event_key, device_id),
                FOREIGN KEY(device_id) REFERENCES push_devices(id)
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS push_deliveries_pending ON push_deliveries(status, next_attempt_at, created_at)"
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS public_service_requests (
                id TEXT PRIMARY KEY,
                customer_name TEXT NOT NULL,
                phone TEXT,
                email TEXT,
                address TEXT,
                requested_service_type TEXT NOT NULL,
                urgency TEXT NOT NULL,
                summary TEXT NOT NULL,
                preferred_date TEXT,
                created_at TEXT NOT NULL,
                claimed_at TEXT,
                claimed_by TEXT
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS documents (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                content_type TEXT NOT NULL,
                kind TEXT NOT NULL,
                service_call_id TEXT,
                invoice_id TEXT,
                estimate_id TEXT,
                maintenance_contract_id TEXT,
                customer_equipment_id TEXT,
                equipment_name TEXT,
                customer_name TEXT,
                stored_path TEXT NOT NULL,
                created_at TEXT NOT NULL
            )
            """
        )
        ensure_column(connection, "documents", "invoice_id", "TEXT")
        ensure_column(connection, "documents", "estimate_id", "TEXT")
        ensure_column(connection, "documents", "maintenance_contract_id", "TEXT")
        ensure_column(connection, "documents", "customer_equipment_id", "TEXT")
        ensure_column(connection, "documents", "equipment_name", "TEXT")
        # Existing rows stay explicitly unverified. Never hash today's disk file
        # to invent historical upload evidence during a migration or download.
        ensure_column(connection, "documents", "file_size_bytes", "INTEGER")
        ensure_column(connection, "documents", "file_sha256", "TEXT")
        document_upload_storage.initialize(connection)
        ensure_column(connection, "documents", "upload_operation_id", "TEXT")
        ensure_column(connection, "documents", "upload_actor_email", "TEXT")
        ensure_column(connection, "documents", "upload_request_sha256", "TEXT")
        connection.execute("CREATE UNIQUE INDEX IF NOT EXISTS documents_upload_operation_unique ON documents(upload_operation_id) WHERE upload_operation_id IS NOT NULL")
        connection.execute("""CREATE TRIGGER IF NOT EXISTS documents_upload_operation_immutable_v1
            BEFORE UPDATE OF upload_operation_id,upload_actor_email,upload_request_sha256 ON documents
            WHEN NEW.upload_operation_id IS NOT OLD.upload_operation_id OR NEW.upload_actor_email IS NOT OLD.upload_actor_email OR NEW.upload_request_sha256 IS NOT OLD.upload_request_sha256
            BEGIN SELECT RAISE(ABORT, 'Document upload operation is immutable'); END""")
        connection.execute("""CREATE TRIGGER IF NOT EXISTS documents_upload_proof_immutable_v1
            BEFORE UPDATE OF file_size_bytes,file_sha256 ON documents
            WHEN NEW.file_size_bytes IS NOT OLD.file_size_bytes OR NEW.file_sha256 IS NOT OLD.file_sha256
            BEGIN SELECT RAISE(ABORT, 'Document upload proof is immutable'); END""")
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS payment_collections (
                id TEXT PRIMARY KEY,
                payment_id TEXT NOT NULL UNIQUE,
                invoice_id TEXT,
                invoice_quickbooks_id TEXT,
                customer_name TEXT NOT NULL,
                customer_email TEXT,
                amount REAL NOT NULL,
                method TEXT NOT NULL,
                card_last4 TEXT,
                authorization_reference TEXT,
                processor TEXT,
                notes TEXT,
                collected_by TEXT,
                collected_at TEXT NOT NULL,
                created_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS field_payment_assignments (
                id TEXT PRIMARY KEY,
                invoice_id TEXT NOT NULL,
                customer_name TEXT NOT NULL,
                amount REAL NOT NULL,
                assigned_to TEXT NOT NULL,
                assigned_by TEXT NOT NULL,
                status TEXT NOT NULL,
                created_at TEXT NOT NULL,
                accepted_at TEXT,
                cancelled_at TEXT,
                cancelled_by TEXT,
                collected_amount REAL NOT NULL DEFAULT 0,
                completed_at TEXT,
                completed_by TEXT,
                completion_payment_id TEXT
            )
            """
        )
        ensure_column(connection, "field_payment_assignments", "collected_amount", "REAL NOT NULL DEFAULT 0")
        ensure_column(connection, "field_payment_assignments", "completed_at", "TEXT")
        ensure_column(connection, "field_payment_assignments", "completed_by", "TEXT")
        ensure_column(connection, "field_payment_assignments", "completion_payment_id", "TEXT")
        payment_attempts.initialize_schema(connection)
        catalog_publications.initialize_schema(connection)
        customer_publications.initialize_schema(connection)
        customer_accounts.initialize_schema(connection, ensure_column)
        billing_publications.initialize_schema(connection)
        billing_estimate_jobs.initialize_schema(connection)
        qbo_link_adoption.initialize_schema(connection)
        google_connections.initialize_schema(connection)
        billing_pdf_archive_ledger.initialize_schema(connection)
        google_mail.initialize_schema(connection)
        qbo_change_capture.initialize_schema(connection)
        qbo_document_uploads.initialize_schema(connection)
        time_worker_mappings.initialize_schema(connection)
        time_publications.initialize_schema(connection)
        cloudkit_staff_shares.initialize_schema(connection)
        staff_replica.initialize_schema(connection)
        staff_workspace_source.initialize_schema(connection)
        staff_workspace_selections.initialize_schema(connection)
        staff_billing_delivery.initialize_schema(connection)
        staff_workspace_delivery.initialize_schema(connection)
        staff_workspace_commands.initialize_schema(connection)
        staff_owner_field_edits.initialize_schema(connection)
        staff_invoice_lines.initialize_schema(connection)
        staff_owner_invoice_applications.initialize_schema(connection)
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS customer_communications (
                id TEXT PRIMARY KEY,
                customer_name TEXT NOT NULL,
                customer_email TEXT,
                service_call_id TEXT,
                invoice_id TEXT,
                estimate_id TEXT,
                maintenance_contract_id TEXT,
                channel TEXT NOT NULL,
                direction TEXT NOT NULL,
                recipient TEXT NOT NULL,
                subject TEXT NOT NULL,
                delivery_status TEXT NOT NULL,
                workflow TEXT NOT NULL DEFAULT 'general',
                template_version TEXT NOT NULL DEFAULT 'general-v1',
                actor_email TEXT,
                consent_snapshot_json TEXT,
                provider_status_detail TEXT,
                delivered_at TEXT,
                attachment_file_names_json TEXT,
                provider_message_id TEXT,
                occurred_at TEXT NOT NULL,
                created_at TEXT NOT NULL
            )
            """
        )
        ensure_column(connection, "customer_communications", "maintenance_contract_id", "TEXT")
        ensure_column(connection, "customer_communications", "workflow", "TEXT NOT NULL DEFAULT 'general'")
        ensure_column(connection, "customer_communications", "template_version", "TEXT NOT NULL DEFAULT 'general-v1'")
        ensure_column(connection, "customer_communications", "actor_email", "TEXT")
        ensure_column(connection, "customer_communications", "consent_snapshot_json", "TEXT")
        ensure_column(connection, "customer_communications", "provider_status_detail", "TEXT")
        ensure_column(connection, "customer_communications", "delivered_at", "TEXT")
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS audit_events (
                id TEXT PRIMARY KEY,
                occurred_at TEXT NOT NULL,
                actor_email TEXT NOT NULL,
                action TEXT NOT NULL,
                subject_type TEXT NOT NULL,
                subject_id TEXT,
                metadata_json TEXT NOT NULL DEFAULT '{}'
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS customer_portal_links (
                id TEXT PRIMARY KEY,
                token_hash TEXT NOT NULL UNIQUE,
                customer_name TEXT NOT NULL,
                customer_email TEXT NOT NULL,
                service_call_id TEXT,
                invoice_id TEXT,
                title TEXT NOT NULL,
                appointment_summary TEXT,
                invoice_reference TEXT,
                balance_due REAL,
                estimate_id TEXT,
                estimate_label TEXT,
                estimate_amount REAL,
                estimate_revision TEXT,
                estimate_response_id TEXT,
                estimate_response_name TEXT,
                estimate_responded_at TEXT,
                estimate_resolution_status TEXT,
                estimate_resolution_detail TEXT,
                estimate_resolved_at TEXT,
                estimate_resolved_by TEXT,
                expires_at TEXT NOT NULL,
                revoked_at TEXT,
                opened_count INTEGER NOT NULL DEFAULT 0,
                last_opened_at TEXT,
                created_at TEXT NOT NULL,
                created_by TEXT NOT NULL
            )
            """
        )
        ensure_column(connection, "customer_portal_links", "opened_count", "INTEGER NOT NULL DEFAULT 0")
        ensure_column(connection, "customer_portal_links", "last_opened_at", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_id", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_label", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_amount", "REAL")
        ensure_column(connection, "customer_portal_links", "estimate_revision", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_response_id", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_response_name", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_responded_at", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_resolution_status", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_resolution_detail", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_resolved_at", "TEXT")
        ensure_column(connection, "customer_portal_links", "estimate_resolved_by", "TEXT")
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS qbo_connections (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                realm_id TEXT NOT NULL,
                refresh_token_ciphertext TEXT NOT NULL,
                environment TEXT NOT NULL,
                client_id_fingerprint TEXT NOT NULL,
                authorized_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS qbo_accounting_config (
                realm_id TEXT NOT NULL,
                environment TEXT NOT NULL,
                default_sales_item_ref TEXT NOT NULL,
                default_sales_item_name TEXT NOT NULL,
                default_sales_item_type TEXT NOT NULL,
                default_income_account_ref TEXT NOT NULL,
                default_income_account_name TEXT NOT NULL,
                default_income_account_type TEXT NOT NULL,
                default_expense_account_ref TEXT NOT NULL,
                default_expense_account_name TEXT NOT NULL,
                default_expense_account_type TEXT NOT NULL,
                default_ap_account_ref TEXT NOT NULL,
                default_ap_account_name TEXT NOT NULL,
                default_ap_account_type TEXT NOT NULL,
                default_bank_account_ref TEXT NOT NULL,
                default_bank_account_name TEXT NOT NULL,
                default_bank_account_type TEXT NOT NULL,
                default_credit_card_account_ref TEXT NOT NULL,
                default_credit_card_account_name TEXT NOT NULL,
                default_credit_card_account_type TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                updated_by TEXT NOT NULL,
                PRIMARY KEY(realm_id, environment)
            )
            """
        )
        ensure_column(connection, "qbo_accounting_config", "default_ap_account_ref", "TEXT NOT NULL DEFAULT ''")
        ensure_column(connection, "qbo_accounting_config", "default_ap_account_name", "TEXT NOT NULL DEFAULT ''")
        ensure_column(connection, "qbo_accounting_config", "default_ap_account_type", "TEXT NOT NULL DEFAULT ''")
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS qbo_webhook_events (
                event_id TEXT PRIMARY KEY,
                realm_id TEXT NOT NULL,
                entity_type TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                operation TEXT NOT NULL,
                occurred_at TEXT NOT NULL,
                received_at TEXT NOT NULL,
                acknowledged_at TEXT,
                acknowledged_by TEXT
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS qbo_webhook_events_realm_pending ON qbo_webhook_events(realm_id, acknowledged_at, received_at)"
        )
        # Existing rows have no trustworthy environment/company provenance.
        # Leave them unbound for review rather than guess during migration.
        ensure_column(connection, "qbo_webhook_events", "company_id", "TEXT")
        ensure_column(connection, "qbo_webhook_events", "environment", "TEXT")
        ensure_column(connection, "qbo_webhook_events", "grant_fingerprint", "TEXT")
        ensure_column(connection, "qbo_webhook_events", "deleted_entity_id", "TEXT")
        ensure_column(connection, "qbo_webhook_events", "alternative_ids_json", "TEXT NOT NULL DEFAULT '[]'")
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS supplier_order_attempts (
                idempotency_key TEXT PRIMARY KEY,
                request_hash TEXT NOT NULL,
                purchase_order_id TEXT NOT NULL,
                purchase_order_number TEXT NOT NULL,
                connector_kind TEXT NOT NULL,
                actor_email TEXT NOT NULL,
                request_json TEXT NOT NULL,
                status TEXT NOT NULL,
                acceptance_json TEXT,
                error_code TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS supplier_order_attempts_order ON supplier_order_attempts(purchase_order_id, created_at)"
        )
        connection.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS supplier_order_attempts_one_acceptance ON supplier_order_attempts(purchase_order_id) WHERE status = 'accepted'"
        )
        connection.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS supplier_order_attempts_one_active ON supplier_order_attempts(purchase_order_id) WHERE status IN ('submitting', 'unknown', 'accepted')"
        )
        # Maintenance migrations must not reactivate or promote an existing user.
        if not maintenance.enabled():
            now = utc_now()
            connection.execute(
                """
                INSERT INTO users(email, role, is_active, created_at, updated_at)
                VALUES (?, 'Admin', 1, ?, ?)
                ON CONFLICT(email) DO UPDATE SET role = 'Admin', is_active = 1, updated_at = excluded.updated_at
                """,
                (PRIMARY_ADMIN_EMAIL, now, now),
            )


def user_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "email": row["email"],
        "role": row["role"],
        "isActive": bool(row["is_active"]),
        "createdAt": row["created_at"],
    }


def payment_collection_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"],
        "paymentID": row["payment_id"],
        "invoiceID": row["invoice_id"],
        "invoiceQuickBooksID": row["invoice_quickbooks_id"],
        "customerName": row["customer_name"],
        "customerEmail": row["customer_email"],
        "amount": row["amount"],
        "method": row["method"],
        "cardLast4": row["card_last4"],
        "authorizationReference": row["authorization_reference"],
        "processor": row["processor"],
        "notes": row["notes"],
        "collectedBy": row["collected_by"],
        "collectedAt": row["collected_at"],
        "createdAt": row["created_at"],
    }


def field_payment_assignment_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"],
        "invoiceID": row["invoice_id"],
        "customerName": row["customer_name"],
        "amount": row["amount"],
        "assignedTo": row["assigned_to"],
        "assignedBy": row["assigned_by"],
        "status": row["status"],
        "createdAt": row["created_at"],
        "acceptedAt": row["accepted_at"],
        "cancelledAt": row["cancelled_at"],
        "collectedAmount": row["collected_amount"],
        "completedAt": row["completed_at"],
        "completedBy": row["completed_by"],
        "completionPaymentID": row["completion_payment_id"],
    }


def push_device_record(row: sqlite3.Row) -> dict[str, object]:
    """Return operational metadata only; tokens and fingerprints stay server-side."""
    return {
        "installationID": row["installation_id"],
        "platform": row["platform"],
        "environment": row["environment"],
        "bundleID": row["bundle_id"],
        "appVersion": row["app_version"],
        "appBuild": row["app_build"],
        "registeredAt": row["created_at"],
        "updatedAt": row["updated_at"],
        "isActive": row["deactivated_at"] is None,
    }


def deactivate_push_devices(
    connection: sqlite3.Connection,
    *,
    device_id: str | None = None,
    session_id: str | None = None,
    email: str | None = None,
    installation_id: str | None = None,
) -> int:
    clauses = ["deactivated_at IS NULL"]
    parameters: list[object] = []
    if device_id is not None:
        clauses.append("id = ?")
        parameters.append(device_id)
    if session_id is not None:
        clauses.append("auth_session_id = ?")
        parameters.append(session_id)
    if email is not None:
        clauses.append("email = ?")
        parameters.append(normalize_email(email))
    if installation_id is not None:
        clauses.append("installation_id = ?")
        parameters.append(installation_id)
    if len(clauses) == 1:
        raise ValueError("Push-device deactivation requires a bounded owner")
    where_clause = " AND ".join(clauses)
    rows = connection.execute(
        f"SELECT id FROM push_devices WHERE {where_clause}",
        tuple(parameters),
    ).fetchall()
    if not rows:
        return 0
    now = utc_now()
    device_ids = [str(row["id"]) for row in rows]
    placeholders = ",".join("?" for _ in device_ids)
    connection.execute(
        f"UPDATE push_devices SET deactivated_at = ?, updated_at = ? WHERE id IN ({placeholders})",
        (now, now, *device_ids),
    )
    connection.execute(
        f"""
        UPDATE push_deliveries
        SET status = 'suppressed', updated_at = ?, last_error_code = 'DeviceDeactivated'
        WHERE device_id IN ({placeholders}) AND status = 'pending'
        """,
        (now, *device_ids),
    )
    return len(device_ids)


def process_apple_account_notification(event: dict[str, object]) -> dict[str, object]:
    """Apply one verified Apple event idempotently without retaining its JWS or relay address."""
    event_id = str(event["id"])
    event_type = str(event["type"])
    provider_subject = str(event["providerSubject"])
    event_time = str(event["eventTime"])
    subject_hash = hashlib.sha256(provider_subject.encode("utf-8")).hexdigest()
    received_at = utc_now()
    sessions_revoked = 0
    devices_deactivated = 0
    matched_email: str | None = None
    with db() as connection:
        inserted = connection.execute(
            """
            INSERT OR IGNORE INTO apple_account_events(
                jti, event_type, subject_hash, event_time, received_at,
                matched_email, sessions_revoked, devices_deactivated
            ) VALUES (?, ?, ?, ?, ?, NULL, 0, 0)
            """,
            (event_id, event_type, subject_hash, event_time, received_at),
        ).rowcount
        if inserted == 0:
            return {"accepted": True, "idempotentReplay": True}

        identity = connection.execute(
            "SELECT * FROM apple_identities WHERE provider_subject = ?",
            (provider_subject,),
        ).fetchone()
        identity_was_created_from_session = False
        session_rows = connection.execute(
            """
            SELECT id, email, revoked_at FROM auth_sessions
            WHERE provider = 'apple' AND provider_subject = ?
            """,
            (provider_subject,),
        ).fetchall()
        session_emails = {
            normalize_email(str(row["email"]))
            for row in session_rows
            if is_valid_email(normalize_email(str(row["email"])))
        }
        if identity is not None:
            matched_email = normalize_email(str(identity["email"]))
        elif len(session_emails) == 1:
            matched_email = next(iter(session_emails))
            connection.execute(
                """
                INSERT INTO apple_identities(
                    provider_subject, email, credential_state, relay_enabled,
                    created_at, updated_at, last_event_at
                ) VALUES (?, ?, 'authorized', NULL, ?, ?, NULL)
                """,
                (provider_subject, matched_email, received_at, received_at),
            )
            identity = connection.execute(
                "SELECT * FROM apple_identities WHERE provider_subject = ?",
                (provider_subject,),
            ).fetchone()
            identity_was_created_from_session = True

        apply_identity_event = identity is not None
        if identity is not None and not identity_was_created_from_session:
            latest_identity_change: datetime | None = None
            for raw_value in (identity["updated_at"], identity["last_event_at"]):
                if not isinstance(raw_value, str) or not raw_value:
                    continue
                try:
                    parsed_value = datetime.fromisoformat(raw_value.replace("Z", "+00:00"))
                except ValueError:
                    continue
                if parsed_value.tzinfo is None:
                    continue
                parsed_value = parsed_value.astimezone(timezone.utc)
                if latest_identity_change is None or parsed_value > latest_identity_change:
                    latest_identity_change = parsed_value
            try:
                parsed_event_time = datetime.fromisoformat(event_time.replace("Z", "+00:00"))
            except ValueError:
                parsed_event_time = None
            if (
                parsed_event_time is None
                or parsed_event_time.tzinfo is None
                or (
                    latest_identity_change is not None
                    and parsed_event_time.astimezone(timezone.utc)
                    < latest_identity_change.replace(microsecond=0)
                )
            ):
                apply_identity_event = False

        if apply_identity_event:
            if event_type in {"consent-revoked", "account-deleted"}:
                connection.execute(
                    """
                    UPDATE apple_identities
                    SET credential_state = ?, updated_at = ?, last_event_at = ?
                    WHERE provider_subject = ?
                    """,
                    (event_type, received_at, event_time, provider_subject),
                )
            else:
                connection.execute(
                    """
                    UPDATE apple_identities
                    SET relay_enabled = ?, updated_at = ?, last_event_at = ?
                    WHERE provider_subject = ?
                    """,
                    (1 if event_type == "email-enabled" else 0, received_at, event_time, provider_subject),
                )

        if (
            event_type in {"consent-revoked", "account-deleted"}
            and (identity is None or apply_identity_event)
        ):
            active_session_ids = [
                str(row["id"])
                for row in session_rows
                if row["revoked_at"] is None
            ]
            if active_session_ids:
                placeholders = ",".join("?" for _ in active_session_ids)
                sessions_revoked = connection.execute(
                    f"""
                    UPDATE auth_sessions SET revoked_at = ?
                    WHERE id IN ({placeholders}) AND revoked_at IS NULL
                    """,
                    (received_at, *active_session_ids),
                ).rowcount
                for session_id in active_session_ids:
                    devices_deactivated += deactivate_push_devices(
                        connection,
                        session_id=session_id,
                    )

        connection.execute(
            """
            UPDATE apple_account_events
            SET matched_email = ?, sessions_revoked = ?, devices_deactivated = ?
            WHERE jti = ?
            """,
            (matched_email, sessions_revoked, devices_deactivated, event_id),
        )
        connection.execute(
            """
            INSERT INTO audit_events(
                id, occurred_at, actor_email, action, subject_type, subject_id
            ) VALUES (?, ?, 'apple-notification@appleid.apple.com', ?, 'apple-identity', ?)
            """,
            (str(uuid.uuid4()), received_at, event_type, subject_hash[:24]),
        )
    return {"accepted": True, "idempotentReplay": False}


def queue_staff_push_event(
    *,
    event_key: str,
    recipient_email: str,
    category: str,
    route: str,
    record_id: str,
) -> int:
    """Create one durable delivery per active device without customer/payment content."""
    email = normalize_email(recipient_email)
    try:
        normalized_record_id = str(uuid.UUID(record_id))
    except ValueError as error:
        raise ValueError("Invalid staff notification event") from error
    if (
        not re.fullmatch(r"[A-Za-z0-9:_-]{1,160}", event_key)
        or not is_valid_email(email)
        or category not in {"field-payment-assignment", "customer-service-request"}
        or route not in {"paymentCollection", "serviceRequestsQueue"}
    ):
        raise ValueError("Invalid staff notification event")
    now = utc_now()
    queued = 0
    with db() as connection:
        devices = connection.execute(
            """
            SELECT push_devices.id
            FROM push_devices
            INNER JOIN users ON users.email = push_devices.email
            INNER JOIN auth_sessions ON auth_sessions.id = push_devices.auth_session_id
            WHERE push_devices.email = ?
              AND push_devices.deactivated_at IS NULL
              AND users.is_active = 1
              AND auth_sessions.revoked_at IS NULL
              AND auth_sessions.expires_at > ?
            """,
            (email, now),
        ).fetchall()
        for device in devices:
            queued += connection.execute(
                """
                INSERT INTO push_deliveries(
                    id, event_key, device_id, recipient_email, category, route,
                    record_id, status, attempts, next_attempt_at, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', 0, ?, ?, ?)
                ON CONFLICT(event_key, device_id) DO NOTHING
                """,
                (
                    str(uuid.uuid4()), event_key, device["id"], email, category,
                    route, normalized_record_id, now, now, now,
                ),
            ).rowcount
    if queued:
        PUSH_DELIVERY_WAKE_EVENT.set()
    return queued


def staff_push_payload(row: sqlite3.Row) -> dict[str, object]:
    """Build a generic preview; customer names, addresses, and balances are excluded."""
    if row["category"] == "customer-service-request":
        alert = {
            "title": "New customer request",
            "body": "A customer requested service. Open GunnAire Ops to confirm a time.",
        }
    else:
        alert = {
            "title": "New collection task",
            "body": "Open GunnAire Ops to review an assigned invoice.",
        }
    return {
        "aps": {
            "alert": alert,
            "sound": "default",
        },
        "gunnaire": {
            "version": 1,
            "eventID": row["event_key"],
            "route": row["route"],
            "recordID": row["record_id"],
        },
    }


PERMANENT_APNS_ERROR_REASONS = {
    "BadDeviceToken",
    "DeviceTokenNotForTopic",
    "ExpiredToken",
    "Unregistered",
}
NONRETRYABLE_APNS_ERROR_REASONS = {
    "BadCollapseId",
    "BadExpirationDate",
    "BadMessageId",
    "BadPath",
    "MethodNotAllowed",
    "PayloadTooLarge",
}


def storage_rotation_gate():
    return rotation_gate.RotationGate(DB_PATH.parent)


def rotation_guarded(fallback):
    def decorate(operation):
        from functools import wraps
        @wraps(operation)
        def guarded(*args, **kwargs):
            try:
                with storage_rotation_gate().operation():
                    return operation(*args, **kwargs)
            except rotation_gate.Paused:
                return dict(fallback) if isinstance(fallback, dict) else fallback
        return guarded
    return decorate


@rotation_guarded(0)
def deliver_pending_pushes(
    *,
    sender=send_apns_request,
    now: datetime | None = None,
    limit: int | None = None,
) -> int:
    """Attempt due deliveries once; retries remain durable and assignment creation never waits."""
    if maintenance.enabled():
        return 0
    if not apns_configuration_is_present() or push_token_store() is None:
        return 0
    checked_at = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)
    attempted = 0
    if not PUSH_DELIVERY_LOCK.acquire(blocking=False):
        return 0
    try:
        with db() as connection:
            rows = connection.execute(
                """
                SELECT push_deliveries.*, push_devices.token_ciphertext,
                       push_devices.environment, push_devices.deactivated_at
                FROM push_deliveries
                INNER JOIN push_devices ON push_devices.id = push_deliveries.device_id
                WHERE push_deliveries.status = 'pending'
                  AND push_deliveries.next_attempt_at <= ?
                  AND push_devices.deactivated_at IS NULL
                ORDER BY push_deliveries.created_at ASC
                LIMIT ?
                """,
                (checked_at.isoformat(), limit or APNS_DELIVERY_BATCH_SIZE),
            ).fetchall()

        for row in rows:
            token = decrypt_push_device_token(str(row["token_ciphertext"]))
            if token is None:
                # A storage/key mismatch is not an APNs rejection. Preserve the
                # pending delivery, attempt budget and device for safe recovery.
                continue
            collapse_id = hashlib.sha256(str(row["event_key"]).encode("utf-8")).hexdigest()[:32]
            try:
                status_code, reason, apns_id = sender(
                    device_token=token,
                    environment=str(row["environment"]),
                    payload=staff_push_payload(row),
                    collapse_id=collapse_id,
                )
            except Exception:
                status_code, reason, apns_id = HTTPStatus.SERVICE_UNAVAILABLE, "ProviderConnectionFailed", None
            attempted += 1
            attempt_count = int(row["attempts"]) + 1
            attempted_at = checked_at.isoformat()
            with db() as connection:
                if 200 <= int(status_code) < 300:
                    connection.execute(
                        """
                        UPDATE push_deliveries
                        SET status = 'sent', attempts = ?, last_attempt_at = ?,
                            last_error_code = NULL, apns_id = ?, sent_at = ?, updated_at = ?
                        WHERE id = ? AND status = 'pending'
                        """,
                        (attempt_count, attempted_at, apns_id, attempted_at, attempted_at, row["id"]),
                    )
                    continue

                error_code = reason or f"HTTP{int(status_code)}"
                if reason in PERMANENT_APNS_ERROR_REASONS or int(status_code) == HTTPStatus.GONE:
                    connection.execute(
                        """
                        UPDATE push_deliveries
                        SET status = 'failed', attempts = ?, last_attempt_at = ?,
                            last_error_code = ?, updated_at = ?
                        WHERE id = ? AND status = 'pending'
                        """,
                        (attempt_count, attempted_at, error_code, attempted_at, row["id"]),
                    )
                    deactivate_push_devices(connection, device_id=str(row["device_id"]))
                    continue

                nonretryable = reason in NONRETRYABLE_APNS_ERROR_REASONS or int(status_code) in {
                    HTTPStatus.BAD_REQUEST,
                    HTTPStatus.NOT_FOUND,
                    HTTPStatus.METHOD_NOT_ALLOWED,
                    HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                }
                if nonretryable or attempt_count >= 12:
                    connection.execute(
                        """
                        UPDATE push_deliveries
                        SET status = 'failed', attempts = ?, last_attempt_at = ?,
                            last_error_code = ?, updated_at = ?
                        WHERE id = ? AND status = 'pending'
                        """,
                        (attempt_count, attempted_at, error_code, attempted_at, row["id"]),
                    )
                    continue

                if int(status_code) == HTTPStatus.TOO_MANY_REQUESTS:
                    delay_seconds = min(60 * (2 ** min(attempt_count - 1, 4)), 15 * 60)
                else:
                    # Apple recommends delaying 5xx retries; credential/configuration
                    # corrections use the same bounded queue rather than dropping work.
                    delay_seconds = 15 * 60
                retry_at = (checked_at + timedelta(seconds=delay_seconds)).isoformat()
                connection.execute(
                    """
                    UPDATE push_deliveries
                    SET attempts = ?, last_attempt_at = ?, last_error_code = ?,
                        next_attempt_at = ?, updated_at = ?
                    WHERE id = ? AND status = 'pending'
                    """,
                    (attempt_count, attempted_at, error_code, retry_at, attempted_at, row["id"]),
                )
    finally:
        PUSH_DELIVERY_LOCK.release()
    return attempted


def push_delivery_worker() -> None:
    if maintenance.enabled():
        return None
    while True:
        PUSH_DELIVERY_WAKE_EVENT.wait(timeout=APNS_WORKER_INTERVAL_SECONDS)
        PUSH_DELIVERY_WAKE_EVENT.clear()
        try:
            deliver_pending_pushes()
        except Exception:
            # Readiness reports the durable backlog. The worker never terminates
            # because a provider or local database attempt failed transiently.
            continue


def start_push_delivery_worker() -> threading.Thread | None:
    if maintenance.enabled():
        return None
    worker = threading.Thread(target=push_delivery_worker, name="gunnaire-apns-worker", daemon=True)
    worker.start()
    return worker


def billing_estimate_queue() -> billing_estimate_jobs.EstimateJobs:
    # The mobile request only reserves an immutable proposal. This separate
    # worker is allowed a bounded census before it can reach the existing
    # billing publication's single-use provider-write fence.
    publisher = billing_publications.BillingPublisher(
        db, lambda context, authorize: BillingQBOProvider(
            context, authorize, qbo_authorized_bearer, maximum_documents=500),
        encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
    )
    return billing_estimate_jobs.EstimateJobs(db, publisher)


@rotation_guarded(False)
def run_pending_estimate() -> bool:
    # Hold the shared lock from the claim through provider I/O and persistence.
    if maintenance.enabled():
        return False
    return billing_estimate_queue().run_one()


def billing_estimate_worker() -> None:
    if maintenance.enabled():
        return None
    while True:
        BILLING_ESTIMATE_WAKE_EVENT.wait(timeout=60)
        BILLING_ESTIMATE_WAKE_EVENT.clear()
        try:
            # Serial work stays bounded per wake. Further due rows wait for the
            # next tick; unavailable rows keep a durable not-before timestamp.
            for _ in range(10):
                if not run_pending_estimate():
                    break
        except Exception:
            # The job/attempt fences remain durable. An unexpected failure is
            # retried only after the worker's next bounded wake.
            continue


def start_billing_estimate_worker() -> threading.Thread | None:
    if maintenance.enabled():
        return None
    worker = threading.Thread(target=billing_estimate_worker, name="gunnaire-qbo-estimate-worker", daemon=True)
    worker.start()
    return worker


def scheduled_backup_data_bytes() -> int:
    total = DB_PATH.stat().st_size if DB_PATH.is_file() else 0
    for path in STORAGE_ROOT.rglob("*"):
        if backup_backend.is_transient_storage_entry(path):
            continue
        try:
            if path.is_file():
                total += path.stat().st_size
        except FileNotFoundError:
            continue
    return total


def ensure_scheduled_backup_space(directory: Path) -> None:
    """Refuse a backup that could fill the persistent disk the live data shares."""
    needed = scheduled_backup_data_bytes() * BACKUP_FREE_SPACE_MULTIPLIER + BACKUP_FREE_SPACE_RESERVE_BYTES
    if shutil.disk_usage(directory).free < needed:
        raise backup_backend.BackupVerificationError(
            "Insufficient free disk space for a verified backup; free space or retain fewer backups."
        )


def worker_backup_directories(directory: Path) -> list[Path]:
    """Directories carrying the worker's own artifact prefix (complete or not)."""
    if not directory.is_dir():
        return []
    return [
        path
        for path in directory.iterdir()
        if path.is_dir() and not path.is_symlink() and path.name.startswith(BACKUP_ARTIFACT_PREFIX)
    ]


def scheduled_backup_artifacts(directory: Path) -> list[Path]:
    """Complete artifacts the worker created, newest first by their timestamped names."""
    return sorted(
        (
            path
            for path in worker_backup_directories(directory)
            if (path / backup_backend.MANIFEST_FILENAME).is_file()
        ),
        key=lambda path: path.name,
        reverse=True,
    )


def partial_scheduled_backup_artifacts(directory: Path, *, now: datetime) -> list[Path]:
    """Worker-prefixed directories without a manifest that stopped changing long ago.

    They are what a process that died mid-copy leaves behind; nothing else
    writes under the worker's prefix.
    """
    cutoff = now.timestamp() - BACKUP_PARTIAL_ARTIFACT_MAX_AGE_SECONDS
    stale: list[Path] = []
    for path in worker_backup_directories(directory):
        if (path / backup_backend.MANIFEST_FILENAME).is_file():
            continue
        try:
            newest = max([path.stat().st_mtime] + [entry.stat().st_mtime for entry in path.rglob("*")])
        except OSError:
            continue
        if newest < cutoff:
            stale.append(path)
    return stale


@maintenance.operational
def sweep_partial_scheduled_backups(directory: Path, *, now: datetime) -> int:
    removed = 0
    for path in partial_scheduled_backup_artifacts(directory, now=now):
        shutil.rmtree(path, ignore_errors=True)
        removed += 1
    return removed


@maintenance.operational
def prune_scheduled_backups(directory: Path, *, keep: int, protect: set[str]) -> int:
    """Delete worker-created artifacts beyond the newest `keep`, never a protected one.

    `protect` holds artifact IDs (manifest hash prefixes) that must survive: the
    artifact readiness cites and the one just created.
    """
    removed = 0
    for artifact in scheduled_backup_artifacts(directory)[keep:]:
        try:
            manifest_id = backup_backend.sha256_file(artifact / backup_backend.MANIFEST_FILENAME)[:16]
        except OSError:
            manifest_id = None
        if manifest_id in protect:
            continue
        shutil.rmtree(artifact, ignore_errors=True)
        removed += 1
    return removed


def backup_automation_error(error: BaseException) -> str:
    """A path-free description: OSError text and manifest messages can name files."""
    if isinstance(error, OSError):
        return f"OSError errno {error.errno}"
    return f"{type(error).__name__}: {str(error).split(':', 1)[0].strip()}"[:300]


@maintenance.operational
def record_backup_automation(payload: dict[str, object]) -> None:
    try:
        backup_backend.write_json_atomic(BACKUP_AUTOMATION_STATUS_PATH, payload)
    except OSError:
        pass


@rotation_guarded({"outcome": "rotation-paused"})
def run_scheduled_backup_if_due(now: datetime | None = None, *, force: bool = False) -> dict[str, object]:
    """Create, verify, and retain an in-service backup once the last verified one reaches the interval.

    The SQLite copy uses the online backup API, so the snapshot is consistent
    while requests continue. Document files are copied after the snapshot; the
    upload route writes a file before inserting its row, so every document row
    in the snapshot already has a complete file when it is copied, and a file
    uploaded during the copy can only be an extra the snapshot never references.
    The artifact shares the disk with the live data, so readiness keeps asking
    for an off-host copy.
    """
    if maintenance.enabled():
        return {"outcome": "maintenance"}
    checked_at = now or datetime.now(timezone.utc)
    directory = BACKUP_DIRECTORY
    if not BACKUP_AUTOMATION_ENABLED or directory is None:
        return {"outcome": "disabled"}
    if not BACKUP_LOCK.acquire(blocking=False):
        return {"outcome": "busy"}
    try:
        age_hours = verified_backup_age_hours(checked_at)
        if not force and age_hours is not None and age_hours < BACKUP_INTERVAL_HOURS:
            return {"outcome": "fresh", "ageHours": age_hours}
        attempted_at = checked_at.isoformat()
        cited = cited_backup_artifact_id()
        protect = {cited} if cited else set()
        swept = 0
        pruned = 0
        try:
            directory.mkdir(parents=True, exist_ok=True)
            swept = sweep_partial_scheduled_backups(directory, now=checked_at)
            # Rotate before measuring space so retention (and a lowered retain
            # count) frees the room the next artifact needs. The artifact
            # readiness cites is never removed, and at least one stays.
            pruned = prune_scheduled_backups(directory, keep=max(BACKUP_RETAIN_COUNT - 1, 1), protect=protect)
            ensure_scheduled_backup_space(directory)
            destination = directory / f"{BACKUP_ARTIFACT_PREFIX}{checked_at.strftime('%Y%m%dT%H%M%S%fZ')}"
            summary = backup_backend.create_backup(
                DB_PATH, STORAGE_ROOT, destination, state_file=BACKUP_STATUS_PATH, created_at=checked_at
            )
        except Exception as error:  # noqa: BLE001 - every failure is recorded for readiness
            description = backup_automation_error(error)
            record_backup_automation(
                {"attemptedAt": attempted_at, "outcome": "failed", "error": description, "swept": swept, "pruned": pruned}
            )
            return {"outcome": "failed", "error": description}
        record: dict[str, object] = {
            "attemptedAt": attempted_at,
            "outcome": "verified",
            "artifactID": summary["artifactID"],
            "documentCount": summary["documentCount"],
            "totalBytes": summary["totalBytes"],
            "swept": swept,
        }
        try:
            pruned += prune_scheduled_backups(
                directory, keep=BACKUP_RETAIN_COUNT, protect=protect | {str(summary["artifactID"])}
            )
        except OSError as error:
            # The backup itself is verified and recorded; only rotation failed.
            record["pruneError"] = backup_automation_error(error)
        record["pruned"] = pruned
        record_backup_automation(record)
        return {"outcome": "verified", "artifactID": summary["artifactID"], "pruned": pruned, "swept": swept}
    finally:
        BACKUP_LOCK.release()


def backup_worker() -> None:
    if maintenance.enabled():
        return None
    BACKUP_WAKE_EVENT.wait(timeout=BACKUP_WORKER_STARTUP_DELAY_SECONDS)
    consecutive_failures = 0
    while not BACKUP_WORKER_STOP_EVENT.is_set():
        BACKUP_WAKE_EVENT.clear()
        try:
            outcome = run_scheduled_backup_if_due()
        except Exception:
            # Failures are recorded for readiness; the worker never terminates.
            outcome = {"outcome": "failed"}
        consecutive_failures = consecutive_failures + 1 if outcome.get("outcome") == "failed" else 0
        # A persistent failure backs off (doubling, capped at the backup
        # interval) instead of repeating the full copy every check.
        delay = min(
            BACKUP_WORKER_CHECK_SECONDS * (2 ** min(consecutive_failures, 8)),
            BACKUP_INTERVAL_HOURS * 3600,
        )
        BACKUP_WAKE_EVENT.wait(timeout=delay)


def start_backup_worker() -> threading.Thread | None:
    if maintenance.enabled():
        return None
    if not BACKUP_AUTOMATION_ENABLED or BACKUP_DIRECTORY is None:
        return None
    BACKUP_WORKER_STOP_EVENT.clear()
    worker = threading.Thread(target=backup_worker, name="gunnaire-backup-worker", daemon=True)
    worker.start()
    return worker


def reconcile_field_payment_assignments(
    connection: sqlite3.Connection,
    *,
    invoice_id: str | None,
    actor_email: str,
    actor_role: object,
    payment_id: str,
    occurred_at: str,
) -> list[tuple[str, str]]:
    """Advance only authorized active tasks from durable payment records.

    A field technician may affect only their own assignment. Office collectors
    may close the active task because the invoice was collected centrally. The
    total is recomputed from idempotent payment rows, so retries never double
    count a partial collection.
    """
    if not invoice_id or not actor_email:
        return []

    query = """
        SELECT * FROM field_payment_assignments
        WHERE invoice_id = ? AND status IN ('pending', 'accepted')
    """
    parameters: tuple[object, ...] = (invoice_id,)
    if actor_role == "Field Technician":
        query += " AND assigned_to = ?"
        parameters += (actor_email,)

    changes: list[tuple[str, str]] = []
    for assignment in connection.execute(query, parameters).fetchall():
        payment_query = """
            SELECT COALESCE(SUM(amount), 0) AS collected_amount
            FROM payment_collections
            WHERE invoice_id = ? AND created_at >= ?
        """
        payment_parameters: tuple[object, ...] = (invoice_id, assignment["created_at"])
        if actor_role == "Field Technician":
            payment_query += " AND collected_by = ?"
            payment_parameters += (actor_email,)
        total = float(connection.execute(payment_query, payment_parameters).fetchone()["collected_amount"] or 0)
        completed = total + 0.0001 >= float(assignment["amount"])
        next_status = "completed" if completed else "accepted"
        connection.execute(
            """
            UPDATE field_payment_assignments
            SET status = ?, collected_amount = ?,
                accepted_at = COALESCE(accepted_at, ?),
                completed_at = CASE WHEN ? THEN COALESCE(completed_at, ?) ELSE completed_at END,
                completed_by = CASE WHEN ? THEN COALESCE(completed_by, ?) ELSE completed_by END,
                completion_payment_id = CASE WHEN ? THEN COALESCE(completion_payment_id, ?) ELSE completion_payment_id END
            WHERE id = ?
            """,
            (
                next_status,
                total,
                occurred_at,
                completed,
                occurred_at,
                completed,
                actor_email,
                completed,
                payment_id,
                assignment["id"],
            ),
        )
        changes.append((assignment["id"], next_status))
    return changes


def document_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"],
        "filename": row["filename"],
        "contentType": row["content_type"],
        "kind": row["kind"],
        "serviceCallID": row["service_call_id"],
        "invoiceID": row["invoice_id"],
        "estimateID": row["estimate_id"],
        "maintenanceContractID": row["maintenance_contract_id"],
        "customerEquipmentID": row["customer_equipment_id"],
        "equipmentName": row["equipment_name"],
        "customerName": row["customer_name"],
        "createdAt": row["created_at"],
        "fileSizeBytes": row["file_size_bytes"],
        "fileSHA256": row["file_sha256"],
    }


def document_contains_financial_data(row: sqlite3.Row) -> bool:
    """Classify records that can expose billing or payment data.

    Files created in the field remain available to active staff, while invoice,
    estimate, payment, receipt, and bill artifacts are restricted to the roles
    that are allowed to handle billing documents. Checking both the stored kind
    and the billing references protects older uploads whose kind predates the
    current document taxonomy.
    """
    return document_storage.financial_document(row)


def document_is_maintenance_agreement(row: sqlite3.Row) -> bool:
    return bool(
        row["maintenance_contract_id"] or
        str(row["kind"] or "").strip().lower() == "maintenance_agreement"
    )


def communication_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"],
        "customerName": row["customer_name"],
        "customerEmail": row["customer_email"],
        "serviceCallID": row["service_call_id"],
        "invoiceID": row["invoice_id"],
        "estimateID": row["estimate_id"],
        "channel": row["channel"],
        "direction": row["direction"],
        "recipient": row["recipient"],
        "subject": row["subject"],
        "deliveryStatus": row["delivery_status"],
        "workflow": row["workflow"],
        "templateVersion": row["template_version"],
        "actorEmail": row["actor_email"],
        "consentSnapshot": json.loads(row["consent_snapshot_json"]) if row["consent_snapshot_json"] else None,
        "providerStatusDetail": row["provider_status_detail"],
        "deliveredAt": row["delivered_at"],
        "attachmentFileNames": json.loads(row["attachment_file_names_json"] or "[]"),
        "providerMessageID": row["provider_message_id"],
        "occurredAt": row["occurred_at"],
        "createdAt": row["created_at"],
    }


def customer_portal_link_is_active(row: sqlite3.Row | None) -> bool:
    if row is None or row["revoked_at"] is not None:
        return False
    try:
        expires_at = datetime.fromisoformat(str(row["expires_at"]).replace("Z", "+00:00"))
    except (TypeError, ValueError):
        return False
    return expires_at.tzinfo is not None and expires_at > datetime.now(timezone.utc)


def customer_portal_link_record(row: sqlite3.Row) -> dict[str, object]:
    """Return management metadata only; the token hash and capability URL never leave storage."""
    return {
        "id": row["id"],
        "customerName": row["customer_name"],
        "customerEmail": row["customer_email"],
        "serviceCallID": row["service_call_id"],
        "invoiceID": row["invoice_id"],
        "title": row["title"],
        "appointmentSummary": row["appointment_summary"],
        "invoiceReference": row["invoice_reference"],
        "balanceDue": row["balance_due"],
        "estimateID": row["estimate_id"],
        "estimateLabel": row["estimate_label"],
        "estimateAmount": row["estimate_amount"],
        "estimateRevision": row["estimate_revision"],
        "estimateResponseID": row["estimate_response_id"],
        "estimateResponseName": row["estimate_response_name"],
        "estimateRespondedAt": row["estimate_responded_at"],
        "estimateResolutionStatus": row["estimate_resolution_status"],
        "estimateResolutionDetail": row["estimate_resolution_detail"],
        "estimateResolvedAt": row["estimate_resolved_at"],
        "estimateResolvedBy": row["estimate_resolved_by"],
        "expiresAt": row["expires_at"],
        "revokedAt": row["revoked_at"],
        "openedCount": max(int(row["opened_count"] or 0), 0),
        "lastOpenedAt": row["last_opened_at"],
        "createdAt": row["created_at"],
        "createdBy": row["created_by"],
    }


def public_service_request_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"], "customerName": row["customer_name"], "phone": row["phone"],
        "email": row["email"], "address": row["address"],
        "requestedServiceType": row["requested_service_type"], "urgency": row["urgency"],
        "summary": row["summary"], "preferredDate": row["preferred_date"],
        "source": row["source"] or "website", "createdAt": row["created_at"],
        "customerAccountID": row["customer_account_id"],
    }


def audit_event_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "id": row["id"],
        "occurredAt": row["occurred_at"],
        "actorEmail": row["actor_email"],
        "action": row["action"],
        "subjectType": row["subject_type"],
        "subjectID": row["subject_id"],
    }


def qbo_webhook_event_record(row: sqlite3.Row) -> dict[str, object]:
    """Return only reconciliation metadata; webhook data and realm IDs stay server-side."""
    return {
        "id": row["event_id"],
        "entityType": row["entity_type"],
        "entityID": row["entity_id"],
        "operation": row["operation"],
        "occurredAt": row["occurred_at"],
        "receivedAt": row["received_at"],
        "deletedEntityID": row["deleted_entity_id"],
        "alternativeIDs": json.loads(row["alternative_ids_json"]),
    }


def qbo_accounting_configuration_record(row: sqlite3.Row) -> dict[str, object]:
    return {
        "realmID": row["realm_id"],
        "environment": row["environment"],
        "defaultSalesItemRef": row["default_sales_item_ref"],
        "defaultSalesItemName": row["default_sales_item_name"],
        "defaultSalesItemType": row["default_sales_item_type"],
        "defaultIncomeAccountRef": row["default_income_account_ref"],
        "defaultIncomeAccountName": row["default_income_account_name"],
        "defaultIncomeAccountType": row["default_income_account_type"],
        "defaultExpenseAccountRef": row["default_expense_account_ref"],
        "defaultExpenseAccountName": row["default_expense_account_name"],
        "defaultExpenseAccountType": row["default_expense_account_type"],
        "defaultAPAccountRef": row["default_ap_account_ref"],
        "defaultAPAccountName": row["default_ap_account_name"],
        "defaultAPAccountType": row["default_ap_account_type"],
        "defaultBankAccountRef": row["default_bank_account_ref"],
        "defaultBankAccountName": row["default_bank_account_name"],
        "defaultBankAccountType": row["default_bank_account_type"],
        "defaultCreditCardAccountRef": row["default_credit_card_account_ref"],
        "defaultCreditCardAccountName": row["default_credit_card_account_name"],
        "defaultCreditCardAccountType": row["default_credit_card_account_type"],
        "updatedAt": row["updated_at"],
        "updatedBy": row["updated_by"],
    }


def supplier_order_acceptance_record(row: sqlite3.Row, *, replayed: bool) -> dict[str, object]:
    raw = row["acceptance_json"]
    if not isinstance(raw, str) or not raw:
        raise ValueError("Supplier acceptance is unavailable")
    decoded = json.loads(raw)
    if not isinstance(decoded, dict):
        raise ValueError("Supplier acceptance is invalid")
    allowed_keys = {
        "contractVersion",
        "purchaseOrderID",
        "purchaseOrderNumber",
        "connectorKind",
        "externalOrderID",
        "reference",
        "supplierLocation",
        "confirmedUnitCost",
        "confirmedShippingCost",
        "currencyCode",
        "confirmedByEmail",
        "confirmedAt",
        "priceAvailabilityCheckedAt",
        "idempotencyKey",
    }
    safe = {key: value for key, value in decoded.items() if key in allowed_keys}
    safe["replayed"] = replayed
    return safe


def cloudkit_workspace_binding_record(row: sqlite3.Row, company_id: str) -> dict[str, str]:
    return {
        "companyID": company_id,
        "containerID": str(row["container_id"]),
        "environment": str(row["environment"]),
        "replicaID": str(row["replica_id"]),
        "cloudAccountHash": str(row["cloud_account_hash"]),
        "approvedAt": str(row["approved_at"]),
    }


def company_workspace_identity() -> dict[str, object]:
    with db() as connection:
        company = connection.execute("SELECT company_id FROM company_identity WHERE singleton = 1").fetchone()
        if company is None:
            raise sqlite3.DatabaseError("Company identity is missing; restore the original database")
        bindings = connection.execute(
            "SELECT * FROM cloudkit_workspace_bindings ORDER BY container_id, environment"
        ).fetchall()
    return {
        "companyID": str(company["company_id"]),
        "containerID": CLOUDKIT_CONTAINER_ID,
        "bindings": [cloudkit_workspace_binding_record(row, str(company["company_id"])) for row in bindings],
    }


def record_audit_event(
    actor_email: str | None,
    action: str,
    subject_type: str,
    subject_id: str | None = None,
    *,
    connection: sqlite3.Connection | None = None,
) -> None:
    """Record high-impact actions without storing tokens, payment details, or customer content."""
    actor = normalize_email(actor_email)
    if not actor:
        return
    if connection is None:
        with db() as audit_connection:
            record_audit_event(actor, action, subject_type, subject_id, connection=audit_connection)
        return
    connection.execute(
        """
        INSERT INTO audit_events(id, occurred_at, actor_email, action, subject_type, subject_id)
        VALUES (?, ?, ?, ?, ?, ?)
        """,
        (str(uuid.uuid4()), utc_now(), actor, action, subject_type, subject_id),
    )


class GunnAireBackendHandler(BaseHTTPRequestHandler):
    server_version = f"GunnAireBackend/{SERVICE_VERSION}"

    def maintenance_admission(self, method: str) -> bool:
        if not maintenance.enabled():
            return False
        parsed = urlparse(self.path)
        if method == "GET" and not parsed.query and parsed.path in {"/health", "/api/session", "/api/readiness"}:
            return False
        # Close rather than consume an untrusted/large mutation body. Webhooks
        # receive an honest retryable failure, never an acknowledgment.
        self.close_connection = True
        self.write_json({"error": "Maintenance: operation temporarily unavailable",
                         "code": "maintenance_unavailable"},
                        status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
        return True

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        self.send_cors_headers()
        self.end_headers()

    def rotation_request(self, operation, *, health=False):
        if health and urlparse(self.path).path == "/health":
            return operation()
        try:
            with storage_rotation_gate().operation():
                return operation()
        except rotation_gate.Paused:
            self.close_connection = True
            self.write_json({"error": "Temporarily unavailable during storage maintenance", "code": "storage_rotation_paused"},
                            status=HTTPStatus.SERVICE_UNAVAILABLE)

    def do_GET(self) -> None:
        if self.maintenance_admission("GET"):
            return
        self.rotation_request(self._do_GET, health=True)

    def _do_GET(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path == google_connections.CALLBACK_PATH:
            self.handle_google_callback(parsed)
            return
        if parsed.path == "/health":
            self.write_json(
                {"status": "ok", "serviceVersion": SERVICE_VERSION, "time": utc_now()},
                status=HTTPStatus.OK,
                require_auth=False,
            )
            return
        if parsed.path.startswith("/portal/"):
            self.render_customer_portal(unquote(parsed.path.removeprefix("/portal/")).strip())
            return
        if parsed.path in ("/account", "/account/", "/account/verify"):
            self.serve_customer_account_portal()
            return
        if parsed.path == "/api/customer/account":
            self.serve_customer_account()
            return
        if parsed.path == "/api/customer/invoices":
            self.serve_customer_invoices()
            return
        if self.principal() is None:
            self.write_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        if parsed.path == "/api/customer-accounts":
            if not self.require_dispatch_access():
                return
            self.list_customer_accounts()
            return
        if parsed.path.startswith("/api/customer-accounts/"):
            if not self.require_admin():
                return
            account_id = unquote(parsed.path.removeprefix("/api/customer-accounts/")).strip("/")
            self.get_customer_account(account_id)
            return
        if parsed.path == "/api/session":
            self.write_json({"user": self.principal()})
            return
        if parsed.path == "/api/google/connection" or parsed.path.startswith("/api/google/authorizations/"):
            self.handle_google_connection(parsed, method="GET")
            return
        if parsed.path.startswith("/api/google/mail/"):
            self.handle_google_mail(parsed, method="GET")
            return
        if parsed.path in ("/api/google/drive/billing-pdf-intents",
                           "/api/google/drive/billing-pdf-intents/identity",
                           "/api/google/drive/billing-pdf-intents/artifact"):
            self.handle_billing_pdf_archive(parsed, method="GET")
            return
        if parsed.path == "/api/payment-attempts" or parsed.path.startswith("/api/payment-attempts/"):
            self.handle_payment_attempt(parsed, method="GET")
            return
        if parsed.path in ("/api/field-payment-review", "/api/field-payment-review/context"):
            self.handle_field_payment_review(parsed)
            return
        if parsed.path == "/api/catalog-publications" or parsed.path.startswith("/api/catalog-publications/"):
            self.handle_catalog_publication(parsed, method="GET")
            return
        if parsed.path == "/api/time-worker-mappings" or parsed.path.startswith("/api/time-worker-mappings/"):
            self.handle_time_worker_mapping(parsed, method="GET")
            return
        if parsed.path == "/api/time-publications" or parsed.path.startswith("/api/time-publications/"):
            self.handle_time_publication(parsed, method="GET")
            return
        if parsed.path == "/api/customer-publications" or parsed.path.startswith("/api/customer-publications/"):
            self.handle_customer_publication(parsed, method="GET")
            return
        if parsed.path == "/api/qbo-link-reviews" or parsed.path.startswith("/api/qbo-link-reviews/"):
            self.handle_qbo_link_review(parsed, method="GET")
            return
        if parsed.path == "/api/qbo-document-uploads" or parsed.path.startswith("/api/qbo-document-uploads/"):
            self.handle_qbo_document_upload(parsed, method="GET")
            return
        if parsed.path == "/api/qbo/change-capture":
            self.handle_qbo_change_capture(parsed, method="GET")
            return
        if parsed.path == "/api/billing-publications" or parsed.path.startswith("/api/billing-publications/") or parsed.path in ("/api/job-billing-assignments", "/api/job-billing-assignments/connection"):
            self.handle_billing_publication(parsed, method="GET")
            return
        if parsed.path == "/api/workspace":
            if not self.require_application_session():
                return
            try:
                workspace = company_workspace_identity()
            except sqlite3.Error:
                self.write_json({"error": "Company workspace identity is unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
                return
            self.write_json({"user": self.principal(), "workspace": workspace})
            return
        if parsed.path == "/api/workspace/staff-shares" or parsed.path.startswith("/api/workspace/staff-shares/"):
            self.handle_cloudkit_staff_share(parsed, method="GET")
            return
        if parsed.path == "/api/workspace/replica-records":
            self.handle_staff_replica(parsed, method="GET")
            return
        if parsed.path == "/api/workspace/full-records":
            self.handle_staff_workspace_source(parsed, method="GET")
            return
        if parsed.path == "/api/workspace/invoice-line-requests" or parsed.path.startswith("/api/workspace/invoice-line-requests/"):
            self.handle_staff_invoice_line_review(parsed)
            return
        if parsed.path == "/api/workspace/invoice-applications" or parsed.path.startswith("/api/workspace/invoice-applications/"):
            self.handle_staff_owner_invoice_applications(parsed, method="GET")
            return
        if parsed.path == "/api/workspace/field-edits" or parsed.path.startswith("/api/workspace/field-edits/"):
            self.handle_staff_owner_field_edits(parsed, method="GET")
            return
        if parsed.path == "/api/customer-financing":
            self.write_json(customer_financing_readiness())
            return
        if parsed.path == "/api/readiness":
            if not self.require_admin():
                return
            self.write_json(backend_readiness_snapshot())
            return
        if parsed.path == "/api/supplier-connectors":
            if not self.require_admin():
                return
            self.write_json({"connectors": supplier_connector_records()})
            return
        if parsed.path == "/api/push-devices/current":
            if not self.require_application_session():
                return
            installation_ids = urllib.parse.parse_qs(parsed.query).get("installationID", [])
            installation_id = installation_ids[0] if len(installation_ids) == 1 else ""
            self.current_push_device(installation_id)
            return
        if parsed.path == "/api/qbo/accounting-config":
            context = current_qbo_connection_context()
            if context is None:
                self.write_json({"error": "QuickBooks is not connected"}, status=HTTPStatus.CONFLICT)
                return
            realm_id, environment = context
            with db() as connection:
                row = connection.execute(
                    "SELECT * FROM qbo_accounting_config WHERE realm_id = ? AND environment = ?",
                    (realm_id, environment),
                ).fetchone()
            self.write_json(
                {
                    "realmID": realm_id,
                    "environment": environment,
                    "configuration": qbo_accounting_configuration_record(row) if row is not None else None,
                }
            )
            return
        if parsed.path == "/api/qbo/webhook-events":
            if not self.require_admin():
                return
            realm_id = current_qbo_realm_id()
            if realm_id is None:
                self.write_json({"events": []})
                return
            with db() as connection:
                rows = connection.execute(
                    """
                    SELECT * FROM qbo_webhook_events
                    WHERE realm_id = ? AND acknowledged_at IS NULL
                    ORDER BY occurred_at ASC, event_id ASC LIMIT 500
                    """,
                    (realm_id,),
                ).fetchall()
            self.write_json({"events": [qbo_webhook_event_record(row) for row in rows]})
            return
        if parsed.path == "/api/users":
            if not self.require_admin():
                return
            with db() as connection:
                rows = connection.execute("SELECT * FROM users ORDER BY email").fetchall()
            self.write_json({"users": [user_record(row) for row in rows]})
            return
        if parsed.path == "/api/audit-events":
            if not self.require_admin():
                return
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM audit_events ORDER BY occurred_at DESC LIMIT 200"
                ).fetchall()
            self.write_json({"events": [audit_event_record(row) for row in rows]})
            return
        if parsed.path == "/api/customer-portal-links":
            if not self.require_admin():
                return
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM customer_portal_links ORDER BY created_at DESC LIMIT 200"
                ).fetchall()
            self.write_json({"links": [customer_portal_link_record(row) for row in rows]})
            return
        if parsed.path == "/api/payments":
            if not self.require_financial_access():
                return
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM payment_collections ORDER BY collected_at DESC, created_at DESC LIMIT 500"
                ).fetchall()
            self.write_json({"payments": [payment_collection_record(row) for row in rows]})
            return
        if parsed.path == "/api/field-payment-assignments":
            if not self.require_field_payment_assignment_access():
                return
            principal = self.principal() or {}
            role = principal.get("role")
            with db() as connection:
                if role == "Field Technician":
                    rows = connection.execute(
                        """
                        SELECT * FROM field_payment_assignments
                        WHERE assigned_to = ? AND status IN ('pending', 'accepted')
                        ORDER BY created_at DESC LIMIT 200
                        """,
                        (principal.get("email"),),
                    ).fetchall()
                else:
                    rows = connection.execute(
                        "SELECT * FROM field_payment_assignments ORDER BY created_at DESC LIMIT 500"
                    ).fetchall()
            self.write_json({"assignments": [field_payment_assignment_record(row) for row in rows]})
            return
        if parsed.path.startswith("/api/document-uploads/"):
            operation_id = parsed.path.removeprefix("/api/document-uploads/")
            if parsed.query or re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", operation_id) is None:
                self.write_json({"error": "Use an exact upload recovery endpoint"}, status=HTTPStatus.BAD_REQUEST)
                return
            self.recover_document_upload(operation_id)
            return
        if parsed.path == "/api/documents":
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM documents ORDER BY created_at DESC LIMIT 500"
                ).fetchall()
            if not self.has_billing_document_access():
                rows = [
                    row for row in rows
                    if not document_contains_financial_data(row) or (
                        document_is_maintenance_agreement(row) and
                        self.has_maintenance_agreement_document_access()
                    )
                ]
            self.write_json({"documents": [document_record(row) for row in rows]})
            return
        if parsed.path == "/api/communications":
            if not self.require_admin():
                return
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM customer_communications ORDER BY occurred_at DESC, created_at DESC LIMIT 500"
                ).fetchall()
            self.write_json({"communications": [communication_record(row) for row in rows]})
            return
        if parsed.path == "/api/service-requests":
            if not self.require_dispatch_access():
                return
            with db() as connection:
                rows = connection.execute(
                    "SELECT * FROM public_service_requests WHERE claimed_at IS NULL ORDER BY created_at ASC LIMIT 500"
                ).fetchall()
            self.write_json({"serviceRequests": [public_service_request_record(row) for row in rows]})
            return
        if parsed.path.startswith("/api/documents/"):
            parts = parsed.path.removeprefix("/api/documents/").split("/")
            if (parsed.query or len(parts) != 2 or parts[1] not in ("download", "manifest")
                    or re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", parts[0]) is None):
                self.write_json({"error": "Use an exact document endpoint"}, status=HTTPStatus.BAD_REQUEST)
                return
            self.download_document(parts[0], manifest_only=parts[1] == "manifest")
            return
        self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        if self.maintenance_admission("POST"):
            return
        self.rotation_request(self._do_POST)

    def _do_POST(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path.startswith("/portal/") and parsed.path.endswith("/estimate-response"):
            token = unquote(
                parsed.path.removeprefix("/portal/").removesuffix("/estimate-response")
            ).strip("/")
            self.record_customer_portal_estimate_response(token)
            return
        if parsed.path == "/api/qbo/webhooks":
            self.receive_qbo_webhook()
            return
        if parsed.path == "/api/auth/apple/notifications":
            self.receive_apple_account_notification()
            return
        if parsed.path == "/api/public/service-requests":
            self.store_public_service_request()
            return
        if parsed.path == "/api/customer/magic-link":
            self.request_customer_magic_link()
            return
        if parsed.path == "/api/customer/magic-link/consume":
            self.consume_customer_magic_link()
            return
        if parsed.path == "/api/customer/service-requests":
            self.create_customer_service_request()
            return
        if parsed.path == "/api/auth/apple":
            self.exchange_apple_identity()
            return
        if parsed.path == "/api/auth/google":
            self.exchange_google_identity()
            return
        if self.principal() is None:
            self.write_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        if parsed.path == "/api/auth/logout":
            self.revoke_application_session()
            return
        if parsed.path == "/api/google/authorizations" or parsed.path.startswith("/api/google/authorizations/") or parsed.path == "/api/google/connection/disconnect":
            self.handle_google_connection(parsed, method="POST")
            return
        if parsed.path.startswith("/api/google/mail/"):
            self.handle_google_mail(parsed, method="POST")
            return
        if parsed.path.startswith("/api/google/drive/billing-pdf-intents"):
            self.handle_billing_pdf_archive(parsed, method="POST")
            return
        if parsed.path == "/api/payment-attempts" or parsed.path.startswith("/api/payment-attempts/"):
            self.handle_payment_attempt(parsed, method="POST")
            return
        if parsed.path == "/api/catalog-publications" or parsed.path.startswith("/api/catalog-publications/"):
            self.handle_catalog_publication(parsed, method="POST")
            return
        if parsed.path == "/api/time-worker-mappings" or parsed.path.startswith("/api/time-worker-mappings/"):
            self.handle_time_worker_mapping(parsed, method="POST")
            return
        if parsed.path == "/api/time-publications" or parsed.path.startswith("/api/time-publications/"):
            self.handle_time_publication(parsed, method="POST")
            return
        if parsed.path == "/api/customer-publications" or parsed.path.startswith("/api/customer-publications/"):
            self.handle_customer_publication(parsed, method="POST")
            return
        if parsed.path == "/api/qbo-link-reviews" or parsed.path.startswith("/api/qbo-link-reviews/"):
            self.handle_qbo_link_review(parsed, method="POST")
            return
        if parsed.path == "/api/qbo-document-uploads" or parsed.path.startswith("/api/qbo-document-uploads/"):
            self.handle_qbo_document_upload(parsed, method="POST")
            return
        if parsed.path == "/api/qbo/change-capture":
            self.handle_qbo_change_capture(parsed, method="POST")
            return
        if parsed.path == "/api/billing-publications" or parsed.path.startswith("/api/billing-publications/") or parsed.path == "/api/job-billing-assignments":
            self.handle_billing_publication(parsed, method="POST")
            return
        if parsed.path == "/api/workspace/bind":
            if not self.require_application_session() or not self.require_admin():
                return
            self.approve_cloudkit_workspace()
            return
        if parsed.path == "/api/workspace/staff-shares" or parsed.path.startswith("/api/workspace/staff-shares/"):
            self.handle_cloudkit_staff_share(parsed, method="POST")
            return
        if parsed.path == "/api/workspace/replica-records":
            self.handle_staff_replica(parsed, method="POST")
            return
        if parsed.path == "/api/workspace/full-records":
            self.handle_staff_workspace_source(parsed, method="POST")
            return
        if parsed.path.startswith("/api/workspace/field-edits/"):
            self.handle_staff_owner_field_edits(parsed, method="POST")
            return
        if parsed.path == "/api/workspace/invoice-applications" or parsed.path.startswith("/api/workspace/invoice-applications/"):
            self.handle_staff_owner_invoice_applications(parsed, method="POST")
            return
        if parsed.path == "/api/push-devices":
            if not self.require_application_session():
                return
            self.register_push_device()
            return
        if parsed.path == "/api/users":
            if not self.require_admin():
                return
            self.upsert_user()
            return
        if parsed.path == "/api/documents":
            self.store_document()
            return
        if parsed.path == "/api/payments":
            if not self.require_payment_collector():
                return
            self.store_payment_collection()
            return
        if parsed.path == "/api/field-payment-assignments":
            if not self.require_field_payment_assignment_management():
                return
            self.create_field_payment_assignment()
            return
        if parsed.path.startswith("/api/field-payment-assignments/") and parsed.path.endswith("/accept"):
            if not self.require_field_payment_assignment_access():
                return
            assignment_id = unquote(parsed.path.removeprefix("/api/field-payment-assignments/").removesuffix("/accept")).strip()
            self.accept_field_payment_assignment(assignment_id)
            return
        if parsed.path == "/api/communications":
            if not self.require_communication_sender():
                return
            self.store_customer_communication()
            return
        if parsed.path == "/api/customer-portal-links":
            if not self.require_admin():
                return
            self.create_customer_portal_link()
            return
        if parsed.path.startswith("/api/customer-portal-links/") and parsed.path.endswith("/estimate-response-resolution"):
            if not self.require_admin():
                return
            link_id = unquote(
                parsed.path.removeprefix("/api/customer-portal-links/")
                .removesuffix("/estimate-response-resolution")
            ).strip("/")
            self.resolve_customer_portal_estimate_response(link_id)
            return
        if parsed.path.startswith("/api/customer-accounts/") and parsed.path.endswith("/link"):
            if not self.require_admin():
                return
            account_id = unquote(parsed.path.removeprefix("/api/customer-accounts/").removesuffix("/link")).strip("/")
            self.link_customer_account(account_id)
            return
        if parsed.path.startswith("/api/service-requests/") and parsed.path.endswith("/claim"):
            if not self.require_dispatch_access():
                return
            request_id = unquote(parsed.path.removeprefix("/api/service-requests/").removesuffix("/claim")).strip()
            self.claim_public_service_request(request_id)
            return
        if parsed.path == "/api/qbo/exchange":
            if not self.require_admin():
                return
            self.exchange_qbo_authorization_code()
            return
        if parsed.path == "/api/qbo/accounting-config":
            if not self.require_admin():
                return
            self.store_qbo_accounting_configuration()
            return
        if parsed.path == "/api/qbo/refresh":
            if not self.require_admin():
                return
            self.refresh_qbo_access_token()
            return
        if parsed.path == "/api/qbo/revoke":
            if not self.require_admin():
                return
            self.revoke_qbo_token()
            return
        if parsed.path == "/api/qbo/webhook-events/acknowledge":
            if not self.require_admin():
                return
            self.acknowledge_qbo_webhook_events()
            return
        if parsed.path == "/api/supplier-connectors/orders":
            if not self.require_admin():
                return
            self.submit_supplier_connector_order()
            return
        self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND)

    def do_DELETE(self) -> None:
        if self.maintenance_admission("DELETE"):
            return
        self.rotation_request(self._do_DELETE)

    def _do_DELETE(self) -> None:
        parsed = urlparse(self.path)
        if self.principal() is None:
            self.write_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        if parsed.path.startswith("/api/push-devices/"):
            if not self.require_application_session():
                return
            installation_id = unquote(parsed.path.removeprefix("/api/push-devices/")).strip()
            self.unregister_push_device(installation_id)
            return
        if parsed.path.startswith("/api/users/"):
            if not self.require_admin():
                return
            email = normalize_email(unquote(parsed.path.removeprefix("/api/users/")))
            if not email:
                self.write_json({"error": "Missing email"}, status=HTTPStatus.BAD_REQUEST)
                return
            if email == PRIMARY_ADMIN_EMAIL:
                self.write_json({"error": "Primary admin cannot be deactivated"}, status=HTTPStatus.BAD_REQUEST)
                return
            now = utc_now()
            with db() as connection:
                connection.execute(
                    "UPDATE users SET is_active = 0, updated_at = ? WHERE email = ?",
                    (now, email),
                )
                deactivate_push_devices(connection, email=email)
            principal = self.principal() or {}
            record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "deactivate", "user", email)
            self.write_json({"email": email, "isActive": False})
            return
        if parsed.path.startswith("/api/customer-portal-links/"):
            if not self.require_admin():
                return
            link_id = unquote(parsed.path.removeprefix("/api/customer-portal-links/")).strip()
            if not re.fullmatch(r"[0-9a-fA-F-]{36}", link_id):
                self.write_json({"error": "Invalid portal link"}, status=HTTPStatus.BAD_REQUEST)
                return
            with db() as connection:
                updated = connection.execute(
                    "UPDATE customer_portal_links SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL",
                    (utc_now(), link_id),
                ).rowcount
            if updated == 0:
                self.write_json({"error": "Portal link not found or already revoked"}, status=HTTPStatus.NOT_FOUND)
                return
            principal = self.principal() or {}
            record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "revoke", "customer-portal-link", link_id)
            self.write_json({"id": link_id, "revoked": True})
            return
        if parsed.path.startswith("/api/field-payment-assignments/"):
            if not self.require_field_payment_assignment_management():
                return
            assignment_id = unquote(parsed.path.removeprefix("/api/field-payment-assignments/")).strip()
            self.cancel_field_payment_assignment(assignment_id)
            return
        self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND)

    def principal(self) -> dict[str, object] | None:
        cached = getattr(self, "_principal", None)
        if cached is not None:
            return cached
        if getattr(self, "_principal_checked", False):
            return None
        self._principal_checked = True

        if AUTH_MODE == "api-token":
            if not API_TOKEN or self.headers.get("Authorization") != f"Bearer {API_TOKEN}":
                return None
            # Compatibility mode for a physically controlled development/LAN server only.
            self._principal = {
                "email": PRIMARY_ADMIN_EMAIL,
                "role": "Admin",
                "isActive": True,
                "createdAt": None,
            }
            return self._principal

        authorization = self.headers.get("Authorization", "").strip()
        if authorization.startswith("Bearer "):
            session_token = authorization.removeprefix("Bearer ").strip()
            session_principal = self.application_session_principal(session_token)
            if session_principal is not None:
                self._principal = session_principal
                return self._principal

        if maintenance.enabled():
            return None
        identity_token = self.headers.get("X-GunnAire-Google-ID-Token", "").strip()
        if not identity_token:
            return None
        try:
            claims = verify_google_identity_token(identity_token)
        except ValueError:
            return None
        email = normalize_email(claims.get("email") if isinstance(claims.get("email"), str) else None)
        with db() as connection:
            row = connection.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
        if row is None or not bool(row["is_active"]):
            return None
        self._principal = user_record(row)
        return self._principal

    def application_session_principal(self, token: str) -> dict[str, object] | None:
        if not 32 <= len(token) <= 512:
            return None
        now = datetime.now(timezone.utc)
        with db() as connection:
            session = connection.execute(
                "SELECT * FROM auth_sessions WHERE token_hash = ? AND revoked_at IS NULL",
                (app_session_token_hash(token),),
            ).fetchone()
            if session is None:
                return None
            try:
                expiration = datetime.fromisoformat(str(session["expires_at"]).replace("Z", "+00:00"))
            except ValueError:
                return None
            if expiration.tzinfo is None or expiration.astimezone(timezone.utc) <= now:
                if not maintenance.enabled():
                    connection.execute(
                        "UPDATE auth_sessions SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL",
                        (now.isoformat(), session["id"]),
                    )
                    deactivate_push_devices(connection, session_id=str(session["id"]))
                return None
            user = connection.execute(
                "SELECT * FROM users WHERE email = ?",
                (normalize_email(session["email"]),),
            ).fetchone()
            if user is None or not bool(user["is_active"]):
                if not maintenance.enabled():
                    deactivate_push_devices(connection, session_id=str(session["id"]))
                return None
            if not maintenance.enabled():
                connection.execute(
                    "UPDATE auth_sessions SET last_used_at = ? WHERE id = ?",
                    (now.isoformat(), session["id"]),
                )
        self._application_session_id = str(session["id"])
        return user_record(user)

    def exchange_apple_identity(self) -> None:
        try:
            raw = self.read_limited_body(20 * 1024)
            payload = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self.write_json({"error": "Invalid Apple authentication request"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        identity_token = payload.get("identityToken") if isinstance(payload, dict) else None
        nonce = payload.get("nonce") if isinstance(payload, dict) else None
        if not isinstance(identity_token, str) or not isinstance(nonce, str):
            self.write_json({"error": "Invalid Apple authentication request"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        try:
            claims = verify_apple_identity_token(identity_token, nonce)
        except ValueError:
            self.write_json({"error": "Apple authentication failed"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        email = normalize_email(claims.get("email") if isinstance(claims.get("email"), str) else None)
        provider_subject = claims.get("sub") if isinstance(claims.get("sub"), str) else ""
        with db() as connection:
            user = connection.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
        if user is None or not bool(user["is_active"]):
            self.write_json({"error": "Business account access is not approved"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
            return
        if not link_apple_identity(email, provider_subject):
            self.write_json(
                {"error": "Apple identity is already linked to another business account"},
                status=HTTPStatus.FORBIDDEN,
                require_auth=False,
            )
            return
        session_token, expires_at = create_app_session(email, "apple", provider_subject)
        record_audit_event(email, "sign-in", "apple-application-session")
        self.write_json(
            {
                "sessionToken": session_token,
                "expiresAt": expires_at,
                "providerSubject": provider_subject,
                "user": user_record(user),
            },
            require_auth=False,
        )

    def receive_apple_account_notification(self) -> None:
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if content_type != "application/json":
            self.write_json(
                {"error": "Invalid Apple account notification"},
                status=HTTPStatus.BAD_REQUEST,
                require_auth=False,
            )
            return
        try:
            raw = self.read_limited_body(20 * 1024)
            body = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self.write_json(
                {"error": "Invalid Apple account notification"},
                status=HTTPStatus.BAD_REQUEST,
                require_auth=False,
            )
            return
        signed_payload = body.get("payload") if isinstance(body, dict) else None
        if (
            not isinstance(body, dict)
            or set(body) != {"payload"}
            or not isinstance(signed_payload, str)
            or not signed_payload
        ):
            self.write_json(
                {"error": "Invalid Apple account notification"},
                status=HTTPStatus.BAD_REQUEST,
                require_auth=False,
            )
            return
        try:
            event = verify_apple_account_notification(signed_payload)
        except ValueError:
            self.write_json(
                {"error": "Apple account notification verification failed"},
                status=HTTPStatus.UNAUTHORIZED,
                require_auth=False,
            )
            return
        try:
            result = process_apple_account_notification(event)
        except sqlite3.Error:
            self.write_json(
                {"error": "Apple account notification processing is unavailable"},
                status=HTTPStatus.SERVICE_UNAVAILABLE,
                require_auth=False,
            )
            return
        self.write_json(result, require_auth=False)

    def exchange_google_identity(self) -> None:
        try:
            raw = self.read_limited_body(20 * 1024)
            payload = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self.write_json({"error": "Invalid Google authentication request"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        identity_token = payload.get("identityToken") if isinstance(payload, dict) else None
        if not isinstance(identity_token, str):
            self.write_json({"error": "Invalid Google authentication request"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        try:
            claims = verify_google_identity_token(identity_token)
        except ValueError:
            self.write_json({"error": "Google authentication failed"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        email = normalize_email(claims.get("email") if isinstance(claims.get("email"), str) else None)
        provider_subject = claims.get("sub") if isinstance(claims.get("sub"), str) else ""
        with db() as connection:
            user = connection.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
        if user is None or not bool(user["is_active"]):
            self.write_json({"error": "Business account access is not approved"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
            return
        session_token, expires_at = create_app_session(email, "google", provider_subject)
        record_audit_event(email, "sign-in", "google-application-session")
        self.write_json(
            {
                "sessionToken": session_token,
                "expiresAt": expires_at,
                "providerSubject": provider_subject,
                "user": user_record(user),
            },
            require_auth=False,
        )

    def require_application_session(self) -> bool:
        principal = self.principal()
        session_id = getattr(self, "_application_session_id", None)
        if principal is not None and isinstance(session_id, str) and session_id:
            return True
        self.write_json(
            {"error": "A current GunnAire application session is required"},
            status=HTTPStatus.FORBIDDEN,
            require_auth=False,
        )
        return False

    def handle_cloudkit_staff_share(self, parsed, *, method):
        parts = parsed.path.removeprefix("/api/workspace/staff-shares/").split("/")
        if len(parts) >= 2 and parts[1] == "field-updates":
            self.handle_staff_field_updates(parsed, method=method, parts=parts)
            return
        if len(parts) >= 2 and parts[1] == "full-selections":
            self.handle_staff_workspace_selection(parsed, method=method, parts=parts)
            return
        if len(parts) >= 2 and parts[1] == "projections":
            self.handle_staff_replica(parsed, method=method, parts=parts)
            return
        if not self.require_application_session():
            return
        service = cloudkit_staff_shares.StaffShares(db, record_audit_event,
                                                   encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        suffix = parsed.path.removeprefix("/api/workspace/staff-shares")
        parts = suffix[1:].split("/") if suffix.startswith("/") else []
        try:
            if method == "GET" and (len(parts) <= 1 or (len(parts) == 2 and parts[1] in ("participant", "owner-authority"))):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise cloudkit_staff_shares.fail("invalid_query", "Use one value for each sharing query field.", 400)
                values = {key: value[0] for key, value in query.items()}
                if len(parts) == 2 and parts[1] == "participant":
                    result = service.lookup_participant(self._application_session_id, parts[0], values)
                else:
                    result = service.read(self._application_session_id, values, parts[0] if parts else None,
                                          administrator=len(parts) == 2)
            elif method == "POST" and not parsed.query:
                payload = json.loads(self.read_limited_body(8192).decode("utf-8"))
                if not parts:
                    result = service.enroll(self._application_session_id, payload)
                elif len(parts) == 2:
                    result = service.change(self._application_session_id, parts[0], parts[1], payload)
                else:
                    raise cloudkit_staff_shares.fail("not_found", "Sharing action not found.", 404)
            else:
                raise cloudkit_staff_shares.fail("not_found", "Sharing action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid CloudKit staff sharing request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Sharing storage is unavailable. Keep the original request for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_staff_field_updates(self, parsed, *, method, parts):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
            encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        try:
            if method != "GET" or len(parts) not in (2, 3):
                raise cloudkit_staff_shares.fail("not_found", "Field update action not found.", 404)
            query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            if any(len(value) != 1 for value in query.values()):
                raise cloudkit_staff_shares.fail("invalid_query", "Use one value per query field.", 400)
            result = staff_workspace_field_updates.StaffWorkspaceFieldUpdates(shares).read_updates(
                self._application_session_id, parts[0], parts[2] if len(parts) == 3 else None,
                {key: value[0] for key, value in query.items()})
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid field update query", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Field updates are unavailable. Original submissions are retained.",
                             "code": "storage_unavailable"}, status=503)

    def handle_staff_workspace_selection(self, parsed, *, method, parts):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
                                                  encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        service = staff_workspace_selections.StaffWorkspaceSelections(shares)
        try:
            if len(parts) >= 4 and parts[3] == "content":
                delivery = staff_workspace_delivery.StaffWorkspaceDelivery(shares)
                if len(parts) == 5 and parts[4] == "cloud-key" and method == "GET":
                    cloud = staff_workspace_cloud.StaffWorkspaceCloud(shares)
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if any(len(value) != 1 for value in query.values()):
                        raise cloudkit_staff_shares.fail("invalid_query", "Use one value per seal-key query field.", 400)
                    payload = {key: value[0] for key, value in query.items()}
                    result = cloud.release_key(self._application_session_id, parts[0], parts[2], payload)
                elif len(parts) == 5 and parts[4] == "cloud-seal" and method in ("GET", "POST"):
                    cloud = staff_workspace_cloud.StaffWorkspaceCloud(shares)
                    if method == "POST" and not parsed.query:
                        payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                    elif method == "GET":
                        query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                        if any(len(value) != 1 for value in query.values()):
                            raise cloudkit_staff_shares.fail("invalid_query", "Use one value per seal query field.", 400)
                        payload = {key: value[0] for key, value in query.items()}
                    else:
                        raise cloudkit_staff_shares.fail("invalid_query", "Seal preparation cannot contain query fields.", 400)
                    result = cloud.seal(self._application_session_id, parts[0], parts[2], payload, prepare=method == "POST")
                elif method == "POST" and len(parts) == 4 and not parsed.query:
                    payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                    result = delivery.prepare(self._application_session_id, parts[0], parts[2], payload)
                elif method == "POST" and len(parts) == 5 and parts[4] == "commands" and not parsed.query:
                    commands = staff_workspace_commands.StaffWorkspaceCommands(shares)
                    payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                    result = commands.submit(self._application_session_id, parts[0], parts[2], payload)
                elif method == "POST" and len(parts) == 5 and parts[4] == "invoice-line-requests" and not parsed.query:
                    payload = qbo_change_capture.strict_json(self.read_limited_body(16384).decode("utf-8"))
                    result = staff_invoice_lines.StaffInvoiceLines(shares).submit(self._application_session_id, parts[0], parts[2], payload)
                elif method == "GET" and len(parts) == 5 and parts[4] == "media":
                    media = staff_workspace_media.StaffWorkspaceMedia(shares)
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if any(len(value) != 1 for value in query.values()):
                        raise cloudkit_staff_shares.fail("invalid_query", "Use one value per media query field.", 400)
                    result = media.authorize(self._application_session_id, parts[0], parts[2],
                                             {key: value[0] for key, value in query.items()})
                elif method == "GET" and len(parts) == 6 and parts[4] == "media" and parts[5] == "bytes":
                    media = staff_workspace_media.StaffWorkspaceMedia(shares)
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if any(len(value) != 1 for value in query.values()):
                        raise cloudkit_staff_shares.fail("invalid_query", "Use one value per media-bytes query field.", 400)
                    with self.document_download_capacity() as admitted:
                        if not admitted:
                            return
                        payload = media.download(self._application_session_id, parts[0], parts[2],
                                                 {key: value[0] for key, value in query.items()},
                                                 storage_root=STORAGE_ROOT)
                        self.write_media_bytes(payload["data"], payload["contentType"], payload["filename"])
                    return
                elif method == "GET" and (len(parts) == 4 or len(parts) == 5 and parts[4] == "chunks"):
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if any(len(value) != 1 for value in query.values()):
                        raise cloudkit_staff_shares.fail("invalid_query", "Use one value per content query field.", 400)
                    result = delivery.read(self._application_session_id, parts[0], parts[2],
                        {key: value[0] for key, value in query.items()}, chunks=len(parts) == 5)
                else:
                    raise cloudkit_staff_shares.fail("not_found", "Workspace content action not found.", 404)
            elif len(parts) >= 4 and parts[3] == "billing":
                delivery = staff_billing_delivery.StaffBillingDelivery(shares)
                if method == "POST" and len(parts) == 4 and not parsed.query:
                    payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                    result = delivery.prepare(self._application_session_id, parts[0], parts[2], payload)
                elif method == "GET" and (len(parts) == 4 or len(parts) == 5 and parts[4] == "documents"):
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if any(len(value) != 1 for value in query.values()):
                        raise cloudkit_staff_shares.fail("invalid_query", "Use one value per billing query field.", 400)
                    result = delivery.read(self._application_session_id, parts[0], parts[2],
                        {key: value[0] for key, value in query.items()}, documents=len(parts) == 5)
                else:
                    raise cloudkit_staff_shares.fail("not_found", "Billing content action not found.", 404)
            elif method == "POST" and len(parts) == 2 and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                result = service.prepare(self._application_session_id, parts[0], payload)
            elif method == "GET" and (len(parts) == 3 or len(parts) == 4 and parts[3] == "records"):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise cloudkit_staff_shares.fail("invalid_query", "Use one value per selection query field.", 400)
                result = service.read(self._application_session_id, parts[0], parts[2],
                                      {key: value[0] for key, value in query.items()}, records=len(parts) == 4)
            else:
                raise cloudkit_staff_shares.fail("not_found", "Full selection action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid full workspace selection request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Selection storage is unavailable. Retain the original operation for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_staff_invoice_line_review(self, parsed):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
            encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        try:
            suffix = parsed.path.removeprefix("/api/workspace/invoice-line-requests")
            parts = suffix[1:].split("/") if suffix else []
            if len(parts) > 1 or parts and not parts[0]:
                raise cloudkit_staff_shares.fail("invalid_request", "Use an exact invoice-line request review endpoint.", 400)
            query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            if any(len(value) != 1 for value in query.values()):
                raise cloudkit_staff_shares.fail("invalid_query", "Use one value per invoice-line review query.", 400)
            result = staff_invoice_lines.StaffInvoiceLines(shares).review(
                self._application_session_id, parts[0] if parts else None,
                {key: value[0] for key, value in query.items()})
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid invoice-line review request", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError, KeyError):
            self.write_json({"error": "Invoice-line review is unavailable. Original saved requests are retained.",
                             "code": "storage_unavailable"}, status=503)

    def handle_staff_owner_invoice_applications(self, parsed, *, method):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
            encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        service = staff_owner_invoice_applications.StaffOwnerInvoiceApplications(shares)
        try:
            suffix = parsed.path.removeprefix("/api/workspace/invoice-applications")
            parts = suffix.removeprefix("/").split("/") if suffix else []
            if method == "GET" and len(parts) == 1:
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise staff_owner_invoice_applications.contract.invalid()
                result = service.read_application(self._application_session_id, parts[0], {key: value[0] for key, value in query.items()})
            elif method == "POST" and len(parts) == 2 and parts[1] in ("prepare", "confirm") and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(staff_owner_invoice_applications.MAX_BYTES).decode("utf-8"))
                result = service.change(self._application_session_id, parts[0], parts[1], payload)
            else:
                raise cloudkit_staff_shares.fail("not_found", "Use an exact office invoice application endpoint.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid office invoice proposal", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError, KeyError, AttributeError):
            self.write_json({"error": "Office invoice recovery is unavailable. Keep the original approved proposal.", "code": "storage_unavailable"}, status=503)

    def handle_staff_owner_field_edits(self, parsed, *, method):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
            encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        service = staff_owner_field_edits.StaffOwnerFieldEdits(shares)
        try:
            suffix = parsed.path.removeprefix("/api/workspace/field-edits")
            parts = suffix.removeprefix("/").split("/") if suffix else []
            if method == "GET" and len(parts) <= 1:
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise cloudkit_staff_shares.fail("invalid_query", "Use one value per field-edit query.", 400)
                result = service.read(self._application_session_id, parts[0] if parts else None,
                    {key: value[0] for key, value in query.items()})
            elif method == "POST" and len(parts) == 2 and parts[1] in ("prepare", "confirm", "keep-office", "confirm-observed", "release") and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(7 * 1024 * 1024).decode("utf-8"))
                result = (service.keep_office(self._application_session_id, parts[0], payload) if parts[1] == "keep-office"
                          else service.confirm_observed(self._application_session_id, parts[0], payload) if parts[1] == "confirm-observed"
                          else service.release_claim(self._application_session_id, parts[0], payload) if parts[1] == "release"
                          else service.change(self._application_session_id, parts[0], parts[1], payload))
            else:
                raise cloudkit_staff_shares.fail("invalid_request", "Use an exact field-edit endpoint.", 400)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid field-edit request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError, KeyError):
            self.write_json({"error": "Field-edit recovery storage is unavailable. Retain saved work.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_staff_workspace_source(self, parsed, *, method):
        # Bound body parsing, encrypted results, and response buffers together.
        # GETs do not consume the mutation slot.
        if method != "POST":
            return self._handle_staff_workspace_source(parsed, method=method)
        slots = WORKSPACE_SOURCE_SLOTS
        if not slots.acquire(timeout=0.25):
            self.write_json({"error": "Workspace source capacity is busy; retain the pending request and retry later",
                             "code": "capacity_busy"}, status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        try:
            return self._handle_staff_workspace_source(parsed, method=method)
        finally:
            slots.release()

    def _handle_staff_workspace_source(self, parsed, *, method):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
                                                  encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        service = staff_workspace_source.StaffWorkspaceSource(shares)
        try:
            if method == "GET":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise cloudkit_staff_shares.fail("invalid_query", "Use one value per owner query field.", 400)
                result = service.source_page(self._application_session_id, {key: value[0] for key, value in query.items()})
            elif method == "POST" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(8 * 1024 * 1024).decode("utf-8"))
                result = service.apply(self._application_session_id, payload)
            else:
                raise cloudkit_staff_shares.fail("invalid_request", "Use the exact original owner source endpoint.", 400)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, RecursionError):
            self.write_json({"error": "Invalid full owner source request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Owner source storage is unavailable. Retain original local work and pending requests.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_staff_replica(self, parsed, *, method, parts=None):
        if not self.require_application_session():
            return
        shares = cloudkit_staff_shares.StaffShares(db, record_audit_event,
                                                  encrypt=encrypt_catalog_payload, decrypt=decrypt_catalog_payload)
        service = staff_replica.StaffReplica(shares)
        try:
            if method == "GET":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if any(len(value) != 1 for value in query.values()):
                    raise cloudkit_staff_shares.fail("invalid_query", "Use one value for each replica query field.", 400)
                payload = {key: value[0] for key, value in query.items()}
                if parts is None:
                    result = service.source_page(self._application_session_id, payload)
                elif len(parts) == 4 and parts[3] in ("cloud-payload", "cloud-key"):
                    result = service.read_cloud_transport(self._application_session_id, parts[0], parts[2], payload,
                                                          content=parts[3] == "cloud-payload")
                elif len(parts) == 3 or (len(parts) == 4 and parts[3] == "payload"):
                    result = service.read_projection(self._application_session_id, parts[0], parts[2], payload, content=len(parts) == 4)
                else:
                    raise cloudkit_staff_shares.fail("not_found", "Replica action not found.", 404)
            elif method == "POST" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(2 * 1024 * 1024 if parts is None else 8192).decode("utf-8"))
                if parts is None:
                    result = service.apply(self._application_session_id, payload)
                elif len(parts) == 2:
                    result = service.projection(self._application_session_id, parts[0], payload)
                else:
                    raise cloudkit_staff_shares.fail("not_found", "Replica action not found.", 404)
            else:
                raise cloudkit_staff_shares.fail("not_found", "Replica action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid operational replica request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Operational replica storage is unavailable. Keep original local work for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def approve_cloudkit_workspace(self) -> None:
        """An explicit, fresh admin approval; never adopt records on login.

        The digest is an admin-approved device assertion, not Apple identity
        attestation. Clients must obtain the actual current CloudKit user ID
        through CKContainer and match both this binding and replica metadata.
        """
        try:
            payload = json.loads(self.read_limited_body(4096).decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            self.write_json({"error": "Invalid workspace approval"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not isinstance(payload, dict):
            self.write_json({"error": "Invalid workspace approval"}, status=HTTPStatus.BAD_REQUEST)
            return
        company_id = payload.get("expectedCompanyID")
        container_id = payload.get("containerID")
        environment = payload.get("environment")
        account_hash = payload.get("cloudAccountHash")
        try:
            valid_company = isinstance(company_id, str) and str(uuid.UUID(company_id)) == company_id
        except ValueError:
            valid_company = False
        if (
            not valid_company
            or container_id != CLOUDKIT_CONTAINER_ID
            or environment not in ("development", "production")
            or not isinstance(account_hash, str)
            or re.fullmatch(r"[0-9a-f]{64}", account_hash) is None
            or payload.get("confirmCompanyDataOwnership") is not True
        ):
            self.write_json({"error": "Invalid or unconfirmed workspace approval"}, status=HTTPStatus.BAD_REQUEST)
            return
        result = None
        created = False
        failure = None
        try:
            with db() as connection:
                # Recheck role, revocation and age inside the write transaction,
                # so a stale authenticated request cannot win a later approval.
                connection.execute("BEGIN IMMEDIATE")
                session = connection.execute(
                    """SELECT s.*, u.role, u.is_active FROM auth_sessions s
                       JOIN users u ON u.email = s.email WHERE s.id = ?""",
                    (getattr(self, "_application_session_id", None),),
                ).fetchone()
                now = datetime.now(timezone.utc)
                is_fresh_admin = False
                if session is not None and session["revoked_at"] is None and session["role"] == "Admin" and bool(session["is_active"]):
                    try:
                        issued = datetime.fromisoformat(str(session["created_at"]).replace("Z", "+00:00"))
                        expires = datetime.fromisoformat(str(session["expires_at"]).replace("Z", "+00:00"))
                        is_fresh_admin = (
                            issued.tzinfo is not None and expires.tzinfo is not None
                            and expires > now
                            and 0 <= (now - issued).total_seconds() <= WORKSPACE_APPROVAL_MAX_SESSION_AGE_SECONDS
                        )
                    except ValueError:
                        pass
                if not is_fresh_admin:
                    failure = (HTTPStatus.FORBIDDEN, "Sign in again as an administrator before approving a company workspace")
                else:
                    company = connection.execute("SELECT company_id FROM company_identity WHERE singleton = 1").fetchone()
                    if company is None:
                        failure = (HTTPStatus.SERVICE_UNAVAILABLE, "Company workspace identity is unavailable")
                    elif company["company_id"] != company_id:
                        failure = (HTTPStatus.CONFLICT, "Company identity changed; reload the verified business session")
                    else:
                        row = connection.execute(
                            "SELECT * FROM cloudkit_workspace_bindings WHERE container_id = ? AND environment = ?",
                            (container_id, environment),
                        ).fetchone()
                        if row is not None and row["cloud_account_hash"] != account_hash:
                            failure = (HTTPStatus.CONFLICT, "A different CloudKit account is already approved; workspace rebinding requires reviewed data migration")
                        elif row is not None:
                            result = cloudkit_workspace_binding_record(row, company_id)
                        else:
                            replica_id = str(uuid.uuid4())
                            connection.execute(
                                """INSERT INTO cloudkit_workspace_bindings
                                   (container_id, environment, replica_id, cloud_account_hash, approved_at, approved_by)
                                   VALUES (?, ?, ?, ?, ?, ?)""",
                                (container_id, environment, replica_id, account_hash, now.isoformat(), session["email"]),
                            )
                            record_audit_event(session["email"], "approve", "cloudkit-workspace", replica_id, connection=connection)
                            row = connection.execute(
                                "SELECT * FROM cloudkit_workspace_bindings WHERE replica_id = ?", (replica_id,)
                            ).fetchone()
                            result = cloudkit_workspace_binding_record(row, company_id)
                            created = True
        except sqlite3.Error:
            self.write_json({"error": "Workspace approval was not saved; retry after storage recovers"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        if failure is not None:
            self.write_json({"error": failure[1]}, status=failure[0])
            return
        self.write_json({"binding": result}, status=HTTPStatus.CREATED if created else HTTPStatus.OK)

    def register_push_device(self) -> None:
        try:
            raw = self.read_limited_body(16 * 1024)
            payload = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self.write_json({"error": "Invalid push registration"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not isinstance(payload, dict):
            self.write_json({"error": "Invalid push registration"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            installation_id = str(uuid.UUID(str(payload.get("installationID") or "")))
        except ValueError:
            self.write_json({"error": "Invalid installation identifier"}, status=HTTPStatus.BAD_REQUEST)
            return
        raw_token = str(payload.get("deviceToken") or "").strip().lower()
        platform = str(payload.get("platform") or "").strip()
        environment = str(payload.get("environment") or "").strip().lower()
        bundle_id = str(payload.get("bundleID") or "").strip()
        app_version = str(payload.get("appVersion") or "").strip()
        app_build = str(payload.get("appBuild") or "").strip()
        if not re.fullmatch(r"[0-9a-f]{32,512}", raw_token) or len(raw_token) % 2 != 0:
            self.write_json({"error": "Invalid APNs device token"}, status=HTTPStatus.BAD_REQUEST)
            return
        if platform not in {"iOS", "macCatalyst"}:
            self.write_json({"error": "Invalid Apple client platform"}, status=HTTPStatus.BAD_REQUEST)
            return
        if environment not in {"development", "production"}:
            self.write_json({"error": "Invalid APNs environment"}, status=HTTPStatus.BAD_REQUEST)
            return
        if bundle_id != APNS_TOPIC or bundle_id != APPLE_CLIENT_ID:
            self.write_json({"error": "Push registration does not match this app"}, status=HTTPStatus.BAD_REQUEST)
            return
        if (
            len(app_version) > 32
            or len(app_build) > 32
            or (app_version and re.fullmatch(r"[A-Za-z0-9._-]+", app_version) is None)
            or (app_build and re.fullmatch(r"[A-Za-z0-9._-]+", app_build) is None)
        ):
            self.write_json({"error": "Invalid app version metadata"}, status=HTTPStatus.BAD_REQUEST)
            return
        session_id = getattr(self, "_application_session_id", None)
        principal = self.principal() or {}
        email = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        if not isinstance(session_id, str) or not session_id or not is_valid_email(email):
            self.write_json({"error": "Application session required"}, status=HTTPStatus.FORBIDDEN)
            return
        try:
            ciphertext = encrypt_push_device_token(raw_token)
        except RuntimeError:
            self.write_json(
                {"error": "Staff notifications are not configured on the server"},
                status=HTTPStatus.SERVICE_UNAVAILABLE,
            )
            return
        fingerprint = hashlib.sha256(raw_token.encode("ascii")).hexdigest()
        now = utc_now()
        with db() as connection:
            existing = connection.execute(
                "SELECT * FROM push_devices WHERE installation_id = ?",
                (installation_id,),
            ).fetchone()
            duplicate_token = connection.execute(
                "SELECT * FROM push_devices WHERE token_fingerprint = ?",
                (fingerprint,),
            ).fetchone()
            if duplicate_token is not None and (existing is None or duplicate_token["id"] != existing["id"]):
                deactivate_push_devices(connection, device_id=str(duplicate_token["id"]))
                connection.execute(
                    """
                    UPDATE push_devices
                    SET token_ciphertext = '', token_fingerprint = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    (f"replaced:{duplicate_token['id']}:{fingerprint}", now, duplicate_token["id"]),
                )
            if existing is None:
                device_id = str(uuid.uuid4())
                connection.execute(
                    """
                    INSERT INTO push_devices(
                        id, installation_id, token_ciphertext, token_fingerprint,
                        email, auth_session_id, platform, environment, bundle_id,
                        app_version, app_build, created_at, updated_at, deactivated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
                    """,
                    (
                        device_id, installation_id, ciphertext, fingerprint, email,
                        session_id, platform, environment, bundle_id,
                        app_version or None, app_build or None, now, now,
                    ),
                )
                response_status = HTTPStatus.CREATED
            else:
                device_id = str(existing["id"])
                if existing["email"] != email or existing["auth_session_id"] != session_id:
                    deactivate_push_devices(connection, device_id=device_id)
                connection.execute(
                    """
                    UPDATE push_devices
                    SET token_ciphertext = ?, token_fingerprint = ?, email = ?,
                        auth_session_id = ?, platform = ?, environment = ?, bundle_id = ?,
                        app_version = ?, app_build = ?, updated_at = ?, deactivated_at = NULL
                    WHERE id = ?
                    """,
                    (
                        ciphertext, fingerprint, email, session_id, platform,
                        environment, bundle_id, app_version or None, app_build or None,
                        now, device_id,
                    ),
                )
                response_status = HTTPStatus.OK
            row = connection.execute("SELECT * FROM push_devices WHERE id = ?", (device_id,)).fetchone()
        record_audit_event(email, "register", "staff-push-device", installation_id)
        self.write_json(
            {"registered": True, "device": push_device_record(row)},
            status=response_status,
        )

    def current_push_device(self, installation_id: str) -> None:
        try:
            normalized_id = str(uuid.UUID(installation_id))
        except ValueError:
            self.write_json({"error": "Invalid installation identifier"}, status=HTTPStatus.BAD_REQUEST)
            return
        session_id = getattr(self, "_application_session_id", None)
        principal = self.principal() or {}
        email = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        with db() as connection:
            row = connection.execute(
                """
                SELECT * FROM push_devices
                WHERE installation_id = ? AND email = ? AND auth_session_id = ?
                  AND deactivated_at IS NULL
                """,
                (normalized_id, email, session_id),
            ).fetchone()
        self.write_json(
            {"registered": row is not None, "device": push_device_record(row) if row is not None else None}
        )

    def unregister_push_device(self, installation_id: str) -> None:
        try:
            normalized_id = str(uuid.UUID(installation_id))
        except ValueError:
            self.write_json({"error": "Invalid installation identifier"}, status=HTTPStatus.BAD_REQUEST)
            return
        session_id = getattr(self, "_application_session_id", None)
        principal = self.principal() or {}
        email = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        with db() as connection:
            deactivated = deactivate_push_devices(
                connection,
                session_id=str(session_id),
                email=email,
                installation_id=normalized_id,
            )
        if deactivated:
            record_audit_event(email, "deactivate", "staff-push-device", normalized_id)
        self.write_json({"installationID": normalized_id, "deactivated": bool(deactivated)})

    def revoke_application_session(self) -> None:
        session_id = getattr(self, "_application_session_id", None)
        principal = self.principal() or {}
        if not isinstance(session_id, str) or not session_id:
            self.write_json({"error": "Application session required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        with db() as connection:
            connection.execute(
                "UPDATE auth_sessions SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL",
                (utc_now(), session_id),
            )
            deactivate_push_devices(connection, session_id=session_id)
        actor = principal.get("email") if isinstance(principal.get("email"), str) else None
        record_audit_event(actor, "sign-out", "application-session", session_id)
        self.write_json({"revoked": True}, require_auth=False)

    def require_admin(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") == "Admin":
            return True
        self.write_json({"error": "Administrator access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def require_payment_collector(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {"Admin", "Field Technician"}:
            return True
        self.write_json({"error": "Field payment access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def require_financial_access(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {"Admin", "Accounting"}:
            return True
        self.write_json({"error": "Financial access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def has_billing_document_access(self) -> bool:
        principal = self.principal()
        return principal is not None and principal.get("role") in document_storage.BILLING_ROLES

    def has_maintenance_agreement_document_access(self) -> bool:
        principal = self.principal()
        return principal is not None and principal.get("role") in {
            "Admin", "Accounting", "Dispatcher", "Field Technician",
        }

    def require_dispatch_access(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {"Admin", "Dispatcher"}:
            return True
        self.write_json({"error": "Dispatcher access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def require_communication_sender(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {
            "Admin", "Accounting", "Dispatcher", "Field Technician", "Standard",
        }:
            return True
        self.write_json({"error": "Active business account required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def require_field_payment_assignment_access(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {
            "Admin", "Accounting", "Dispatcher", "Field Technician",
        }:
            return True
        self.write_json({"error": "Field collection assignment access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def require_field_payment_assignment_management(self) -> bool:
        principal = self.principal()
        if principal is not None and principal.get("role") in {"Admin", "Accounting", "Dispatcher"}:
            return True
        self.write_json({"error": "Field collection assignment management access required"}, status=HTTPStatus.FORBIDDEN, require_auth=False)
        return False

    def read_json(self, *, maximum_bytes: int = 1024 * 1024, release_raw_before_parse=False) -> dict[str, object]:
        # Most JSON routes carry metadata, not documents. Bound allocations
        # before reading; document uploads opt into their existing larger cap.
        # JSONDecodeError preserves the error contract of all existing callers.
        lengths = self.headers.get_all("Content-Length", [])
        if len(lengths) > 1 or self.headers.get("Transfer-Encoding") is not None:
            raise json.JSONDecodeError("Unsupported request framing", "", 0)
        if lengths and re.fullmatch(r"[0-9]+", lengths[0]) is None:
            raise json.JSONDecodeError("Invalid content length", "", 0)
        try:
            length = int(lengths[0]) if lengths else 0
        except ValueError:
            raise json.JSONDecodeError("Invalid content length", "", 0) from None
        if not 0 <= length <= maximum_bytes:
            raise json.JSONDecodeError("Request body size is invalid", "", 0)
        if length == 0:
            return {}
        data = self.rfile.read(length)
        if len(data) != length:
            raise json.JSONDecodeError("Request body is incomplete", "", 0)
        if release_raw_before_parse:
            text = data.decode("utf-8")
            del data
            return json.loads(text)
        return json.loads(data.decode("utf-8"))

    def read_limited_body(self, maximum_bytes: int) -> bytes:
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError as error:
            raise ValueError("Invalid content length") from error
        if not 1 <= length <= maximum_bytes:
            raise ValueError("Request body size is invalid")
        data = self.rfile.read(length)
        if len(data) != length:
            raise ValueError("Request body is incomplete")
        return data

    @maintenance.operational
    def receive_qbo_webhook(self) -> None:
        if not QBO_WEBHOOK_VERIFIER_TOKEN:
            self.write_json(
                {"error": "QuickBooks webhook receiver is not configured"},
                status=HTTPStatus.SERVICE_UNAVAILABLE,
                require_auth=False,
            )
            return
        try:
            raw_payload = self.read_limited_body(QBO_WEBHOOK_MAX_BYTES)
        except ValueError:
            self.write_json({"error": "Invalid webhook body"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if not verify_qbo_webhook_signature(raw_payload, self.headers.get("intuit-signature")):
            self.write_json({"error": "Invalid webhook signature"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return
        try:
            events = parse_qbo_cloudevents(raw_payload)
        except (ValueError, json.JSONDecodeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid QuickBooks CloudEvents payload"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return

        received_at = utc_now()
        stored = 0
        with db() as connection:
            connection.execute("BEGIN IMMEDIATE")
            grant = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
            company = connection.execute("SELECT company_id FROM company_identity WHERE singleton=1").fetchone()
            if grant is not None and company is not None:
                for event in events:
                    if event["realmID"] != grant["realm_id"]:
                        continue
                    stored += connection.execute(
                        """
                        INSERT INTO qbo_webhook_events(
                            event_id, realm_id, entity_type, entity_id, operation,
                            occurred_at, received_at, acknowledged_at, acknowledged_by,
                            company_id, environment, grant_fingerprint, deleted_entity_id, alternative_ids_json
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?, ?, ?)
                        ON CONFLICT(event_id) DO NOTHING
                        """,
                        (
                            event["eventID"], event["realmID"], event["entityType"],
                            event["entityID"], event["operation"], event["occurredAt"], received_at,
                            company["company_id"], grant["environment"], payment_attempts.grant_fingerprint(grant),
                            event["deletedEntityID"], catalog_publications.canonical(event["alternativeIDs"]),
                        ),
                    ).rowcount
        # Always acknowledge a valid signed delivery. Realm-mismatched or duplicate
        # events are intentionally ignored so Intuit does not retry them forever.
        self.write_json({"accepted": True, "stored": stored}, status=HTTPStatus.OK, require_auth=False)

    def acknowledge_qbo_webhook_events(self) -> None:
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        raw_ids = payload.get("eventIDs") if isinstance(payload, dict) else None
        if not isinstance(raw_ids, list) or not 1 <= len(raw_ids) <= 500:
            self.write_json({"error": "Provide 1 to 500 event IDs"}, status=HTTPStatus.BAD_REQUEST)
            return
        event_ids = list(dict.fromkeys(str(value).strip() for value in raw_ids))
        if any(not re.fullmatch(r"[A-Za-z0-9._:-]{1,200}", value) for value in event_ids):
            self.write_json({"error": "Invalid event ID"}, status=HTTPStatus.BAD_REQUEST)
            return
        realm_id = current_qbo_realm_id()
        principal = self.principal() or {}
        actor = principal.get("email") if isinstance(principal.get("email"), str) else None
        acknowledged_at = utc_now()
        updated = 0
        if realm_id is not None:
            placeholders = ",".join("?" for _ in event_ids)
            with db() as connection:
                updated = connection.execute(
                    f"""
                    UPDATE qbo_webhook_events
                    SET acknowledged_at = ?, acknowledged_by = ?
                    WHERE realm_id = ? AND acknowledged_at IS NULL
                      AND event_id IN ({placeholders})
                    """,
                    (acknowledged_at, actor, realm_id, *event_ids),
                ).rowcount
        record_audit_event(actor, "acknowledge", "qbo-webhook-events", str(updated))
        self.write_json({"acknowledged": updated})

    def create_customer_portal_link(self) -> None:
        if not CUSTOMER_PORTAL_ENABLED or portal_url("test") is None:
            self.write_json({"error": "Customer portal is not configured for HTTPS"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not isinstance(payload, dict):
            self.write_json({"error": "Portal link body must be an object"}, status=HTTPStatus.BAD_REQUEST)
            return
        text_fields = (
            "customerName", "customerEmail", "serviceCallID", "invoiceID",
            "title", "appointmentSummary", "invoiceReference", "estimateID",
            "estimateLabel", "estimateRevision",
        )
        if any(payload.get(key) is not None and not isinstance(payload.get(key), str) for key in text_fields):
            self.write_json({"error": "Portal link text fields are invalid"}, status=HTTPStatus.BAD_REQUEST)
            return

        customer_name = (payload.get("customerName") or "").strip()
        customer_email = normalize_email(payload.get("customerEmail"))
        service_call_id = (payload.get("serviceCallID") or "").strip() or None
        invoice_id = (payload.get("invoiceID") or "").strip() or None
        title = (payload.get("title") or "GunnAire service update").strip()
        appointment_summary = (payload.get("appointmentSummary") or "").strip() or None
        invoice_reference = (payload.get("invoiceReference") or "").strip() or None
        estimate_id = (payload.get("estimateID") or "").strip() or None
        estimate_label = (payload.get("estimateLabel") or "").strip() or None
        estimate_revision = (payload.get("estimateRevision") or "").strip().lower() or None

        if not customer_name or not is_valid_email(customer_email) or not (service_call_id or invoice_id):
            self.write_json({"error": "Customer, email, and a job or invoice reference are required"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            service_call_id = str(uuid.UUID(service_call_id)) if service_call_id else None
            invoice_id = str(uuid.UUID(invoice_id)) if invoice_id else None
            estimate_id = str(uuid.UUID(estimate_id)) if estimate_id else None
        except ValueError:
            self.write_json({"error": "Job, invoice, and estimate references must be valid UUIDs"}, status=HTTPStatus.BAD_REQUEST)
            return
        if any(len(value) > limit for value, limit in ((customer_name, 300), (customer_email, 254), (title, 200), (appointment_summary or "", 600), (invoice_reference or "", 160), (service_call_id or "", 80), (invoice_id or "", 80), (estimate_id or "", 80), (estimate_label or "", 100), (estimate_revision or "", 64))):
            self.write_json({"error": "Portal link fields are too long"}, status=HTTPStatus.BAD_REQUEST)
            return

        raw_balance_due = payload.get("balanceDue")
        balance_due: float | None = None
        if raw_balance_due is not None:
            if isinstance(raw_balance_due, bool) or not isinstance(raw_balance_due, (int, float)):
                self.write_json({"error": "Balance due must be a non-negative amount"}, status=HTTPStatus.BAD_REQUEST)
                return
            # Bound arbitrary-precision JSON integers before float conversion.
            if not 0 <= raw_balance_due <= 999_999_999.99:
                self.write_json({"error": "Balance due must be a non-negative amount"}, status=HTTPStatus.BAD_REQUEST)
                return
            balance_due = float(raw_balance_due)
            balance_due = round(balance_due, 2)

        raw_estimate_amount = payload.get("estimateAmount")
        estimate_amount: float | None = None
        estimate_fields_present = (
            estimate_id is not None,
            estimate_label is not None,
            raw_estimate_amount is not None,
            estimate_revision is not None,
        )
        if any(estimate_fields_present) and not all(estimate_fields_present):
            self.write_json({"error": "Estimate approval links require an exact estimate snapshot"}, status=HTTPStatus.BAD_REQUEST)
            return
        if all(estimate_fields_present):
            if (
                isinstance(raw_estimate_amount, bool)
                or not isinstance(raw_estimate_amount, (int, float))
                or not 0 <= raw_estimate_amount <= 999_999_999.99
                or re.fullmatch(r"[0-9a-f]{64}", estimate_revision or "") is None
            ):
                self.write_json({"error": "Estimate approval snapshot is invalid"}, status=HTTPStatus.BAD_REQUEST)
                return
            estimate_amount = round(float(raw_estimate_amount), 2)

        requested_days = payload.get("expiresInDays", 14)
        if isinstance(requested_days, bool):
            self.write_json({"error": "Invalid portal expiry"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            if isinstance(requested_days, str) and re.fullmatch(r"[0-9]+", requested_days.strip()) is None:
                raise ValueError("non-integral expiry")
            if isinstance(requested_days, float) and not requested_days.is_integer():
                raise ValueError("non-integral expiry")
            expires_in_days = int(requested_days)
        except (TypeError, ValueError):
            self.write_json({"error": "Invalid portal expiry"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not 1 <= expires_in_days <= CUSTOMER_PORTAL_MAX_DAYS:
            self.write_json({"error": f"Portal expiry must be between 1 and {CUSTOMER_PORTAL_MAX_DAYS} days"}, status=HTTPStatus.BAD_REQUEST)
            return
        token = secrets.token_urlsafe(32)
        link_id = str(uuid.uuid4())
        created_at = utc_now()
        expires_at = (datetime.now(timezone.utc) + timedelta(days=expires_in_days)).isoformat()
        principal = self.principal() or {}
        actor = principal.get("email") if isinstance(principal.get("email"), str) else "unknown"
        with db() as connection:
            connection.execute(
                """
                INSERT INTO customer_portal_links(
                    id, token_hash, customer_name, customer_email, service_call_id, invoice_id,
                    title, appointment_summary, invoice_reference, balance_due,
                    estimate_id, estimate_label, estimate_amount, estimate_revision,
                    expires_at, created_at, created_by
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    link_id, portal_token_hash(token), customer_name, customer_email,
                    service_call_id, invoice_id, title, appointment_summary,
                    invoice_reference, balance_due, estimate_id, estimate_label,
                    estimate_amount, estimate_revision, expires_at, created_at, actor,
                ),
            )
        record_audit_event(actor, "create", "customer-portal-link", link_id)
        self.write_json({"id": link_id, "url": portal_url(token), "expiresAt": expires_at}, status=HTTPStatus.CREATED)

    def render_customer_portal(self, token: str) -> None:
        if (
            not CUSTOMER_PORTAL_ENABLED
            or customer_portal_origin() is None
            or not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", token)
        ):
            self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        with db() as connection:
            row = connection.execute(
                "SELECT * FROM customer_portal_links WHERE token_hash = ? AND revoked_at IS NULL",
                (portal_token_hash(token),),
            ).fetchone()
            if customer_portal_link_is_active(row):
                opened_at = utc_now()
                updated = connection.execute(
                    """
                    UPDATE customer_portal_links
                    SET opened_count = opened_count + 1, last_opened_at = ?
                    WHERE id = ? AND revoked_at IS NULL
                        AND julianday(expires_at) > julianday('now')
                    """,
                    (opened_at, row["id"]),
                ).rowcount
            else:
                updated = 0
        if updated != 1:
            self.write_json({"error": "This customer link is unavailable"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        items = [("Appointment", row["appointment_summary"]), ("Invoice", row["invoice_reference"])]
        if row["balance_due"] is not None:
            items.append(("Balance due", f"${float(row['balance_due']):,.2f}"))
        if row["estimate_id"] is not None:
            items.append(
                (
                    "Estimate",
                    f"{row['estimate_label']} — ${float(row['estimate_amount']):,.2f}",
                )
            )
        detail_rows = "".join(f"<dt>{html.escape(label)}</dt><dd>{html.escape(str(value))}</dd>" for label, value in items if value)
        if row["estimate_id"] is None:
            estimate_action = "<p>Please contact GunnAire to request changes or ask a question.</p>"
        elif row["estimate_response_id"] is not None:
            estimate_action = (
                "<section class=\"decision confirmed\" aria-labelledby=\"approval-title\">"
                "<h2 id=\"approval-title\">Estimate approved</h2>"
                f"<p>Approval was recorded for {html.escape(str(row['estimate_response_name']))} "
                f"on <time datetime=\"{html.escape(str(row['estimate_responded_at']))}\">"
                f"{html.escape(str(row['estimate_responded_at']))}</time>.</p>"
                "<p>GunnAire will review the approval and contact you with the next step.</p></section>"
            )
        else:
            response_path = f"/portal/{token}/estimate-response"
            estimate_action = f"""
<section class="decision" aria-labelledby="approval-title">
<h2 id="approval-title">Approve this estimate</h2>
<p>Confirm the exact estimate and amount shown above. Approval authorizes GunnAire to proceed with that scope; scheduling and payment remain separate.</p>
<form method="post" action="{html.escape(response_path, quote=True)}">
<label for="approval-name">Your full name</label>
<input id="approval-name" name="approvalName" type="text" maxlength="120" autocomplete="name" required>
<label class="check"><input name="approvalConfirmed" type="checkbox" value="yes" required> I approve this estimate and understand that GunnAire will contact me about scheduling.</label>
<button type="submit">Approve estimate</button>
</form></section>
"""
        content = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>GunnAire service update</title>
<style>body{{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;max-width:42rem;margin:clamp(1rem,7vw,3rem) auto;padding:0 1.25rem;color:CanvasText;background:Canvas}}main{{border:1px solid color-mix(in srgb,CanvasText 18%,transparent);border-radius:16px;padding:clamp(1.25rem,5vw,2rem);box-shadow:0 12px 32px color-mix(in srgb,CanvasText 8%,transparent)}}h1{{font-size:clamp(1.55rem,5vw,2.2rem);line-height:1.15}}h2{{font-size:1.2rem}}dt{{font-weight:650;margin-top:1rem}}dd{{margin:.25rem 0}}.decision{{border-top:1px solid color-mix(in srgb,CanvasText 18%,transparent);margin-top:1.5rem;padding-top:.5rem}}label{{display:block;font-weight:650;margin:.9rem 0 .35rem}}input[type=text]{{box-sizing:border-box;width:100%;font:inherit;padding:.7rem;border:1px solid color-mix(in srgb,CanvasText 35%,transparent);border-radius:8px;background:Canvas;color:CanvasText}}.check{{display:flex;gap:.55rem;align-items:flex-start;font-weight:400;line-height:1.4}}.check input{{margin-top:.25rem}}button{{font:inherit;font-weight:700;padding:.75rem 1rem;border:0;border-radius:10px;background:#d7a928;color:#111;cursor:pointer}}small{{display:block;margin-top:1.5rem;color:color-mix(in srgb,CanvasText 65%,transparent);line-height:1.45}}</style>
</head>
<body><main aria-labelledby="portal-title"><h1 id="portal-title">{html.escape(str(row['title']))}</h1><p>Hello {html.escape(str(row['customer_name']))},</p><dl>{detail_rows}</dl>{estimate_action}<small>This secure link expires <time datetime="{html.escape(str(row['expires_at']))}">{html.escape(str(row['expires_at']))}</time>. Do not forward it.</small></main></body>
</html>"""
        self.write_customer_portal_html(content)

    def write_customer_portal_html(self, content: str, status: HTTPStatus = HTTPStatus.OK) -> None:
        data = content.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=(), payment=()")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
        )
        self.end_headers()
        self.wfile.write(data)

    def record_customer_portal_estimate_response(self, token: str) -> None:
        if (
            not CUSTOMER_PORTAL_ENABLED
            or customer_portal_origin() is None
            or re.fullmatch(r"[A-Za-z0-9_-]{32,128}", token) is None
        ):
            self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            content_length = 0
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if content_type != "application/x-www-form-urlencoded" or not 1 <= content_length <= CUSTOMER_PORTAL_RESPONSE_MAX_BYTES:
            self.write_json({"error": "Invalid approval response"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        try:
            body = self.rfile.read(content_length).decode("utf-8")
            fields = urllib.parse.parse_qs(
                body,
                keep_blank_values=True,
                strict_parsing=True,
                max_num_fields=4,
            )
        except (UnicodeDecodeError, ValueError):
            self.write_json({"error": "Invalid approval response"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        names = fields.get("approvalName", [])
        confirmations = fields.get("approvalConfirmed", [])
        if len(names) != 1 or len(confirmations) != 1:
            self.write_json({"error": "Name and approval confirmation are required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        approval_name = names[0].strip()
        if (
            not approval_name
            or len(approval_name) > 120
            or any(ord(character) < 32 or ord(character) == 127 for character in approval_name)
            or confirmations[0] != "yes"
        ):
            self.write_json({"error": "Name and approval confirmation are required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return

        with db() as connection:
            row = connection.execute(
                "SELECT * FROM customer_portal_links WHERE token_hash = ? AND revoked_at IS NULL",
                (portal_token_hash(token),),
            ).fetchone()
            if (
                not customer_portal_link_is_active(row)
                or row["estimate_id"] is None
            ):
                self.write_json({"error": "This approval link is unavailable"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
                return
            if row["estimate_response_id"] is None:
                response_id = str(uuid.uuid4())
                responded_at = utc_now()
                connection.execute(
                    """
                    UPDATE customer_portal_links
                    SET estimate_response_id = ?, estimate_response_name = ?,
                        estimate_responded_at = ?, estimate_resolution_status = 'pending'
                    WHERE id = ? AND revoked_at IS NULL AND estimate_response_id IS NULL
                        AND julianday(expires_at) > julianday('now')
                    """,
                    (response_id, approval_name, responded_at, row["id"]),
                )
            # Revalidate the capability for both new submissions and replays.
            # A stale initial read must not confirm a link another request revoked.
            row = connection.execute(
                "SELECT * FROM customer_portal_links WHERE token_hash = ? AND revoked_at IS NULL",
                (portal_token_hash(token),),
            ).fetchone()
            if not customer_portal_link_is_active(row):
                self.write_json({"error": "This approval link is unavailable"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
                return
            if row["estimate_response_id"] is None:
                self.write_json({"error": "Approval could not be recorded"}, status=HTTPStatus.CONFLICT, require_auth=False)
                return

        content = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><title>Estimate approved</title><style>body{{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;max-width:40rem;margin:clamp(1rem,8vw,4rem) auto;padding:0 1.25rem;color:CanvasText;background:Canvas}}main{{border:1px solid color-mix(in srgb,CanvasText 18%,transparent);border-radius:16px;padding:clamp(1.25rem,5vw,2rem)}}h1{{font-size:clamp(1.55rem,5vw,2.2rem);line-height:1.15}}small{{color:color-mix(in srgb,CanvasText 65%,transparent)}}</style></head>
<body><main><h1>Estimate approved</h1><p>Thank you, {html.escape(str(row['estimate_response_name']))}. Your approval of {html.escape(str(row['estimate_label']))} for ${float(row['estimate_amount']):,.2f} was recorded.</p><p>GunnAire will review the approval and contact you about scheduling.</p><small>You can close this page.</small></main></body></html>"""
        self.write_customer_portal_html(content)

    def resolve_customer_portal_estimate_response(self, link_id: str) -> None:
        try:
            link_id = str(uuid.UUID(link_id.strip()))
        except (AttributeError, ValueError):
            self.write_json({"error": "Invalid portal link"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not isinstance(payload, dict):
            self.write_json({"error": "Resolution body must be an object"}, status=HTTPStatus.BAD_REQUEST)
            return
        response_id = payload.get("responseID")
        status = payload.get("status")
        detail = payload.get("detail")
        if (
            not isinstance(response_id, str)
            or not isinstance(status, str)
            or (detail is not None and not isinstance(detail, str))
        ):
            self.write_json({"error": "Resolution fields are invalid"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            response_id = str(uuid.UUID(response_id.strip()))
        except ValueError:
            self.write_json({"error": "Invalid response reference"}, status=HTTPStatus.BAD_REQUEST)
            return
        status = status.strip().lower()
        detail = (detail or "").strip() or None
        if status not in {"applied", "needs_attention"} or (detail is not None and len(detail) > 300):
            self.write_json({"error": "Invalid resolution"}, status=HTTPStatus.BAD_REQUEST)
            return
        if status == "needs_attention" and detail is None:
            self.write_json({"error": "Attention resolutions require a safe detail"}, status=HTTPStatus.BAD_REQUEST)
            return

        principal = self.principal() or {}
        actor = principal.get("email") if isinstance(principal.get("email"), str) else "unknown"
        with db() as connection:
            # The write predicate protects the transition across connections.
            # Once applied, all original resolution evidence is immutable.
            updated = connection.execute(
                """
                UPDATE customer_portal_links
                SET estimate_resolution_status = ?, estimate_resolution_detail = ?,
                    estimate_resolved_at = ?, estimate_resolved_by = ?
                WHERE id = ? AND estimate_response_id = ?
                    AND (estimate_resolution_status IS NULL OR estimate_resolution_status != 'applied')
                """,
                (status, detail, utc_now(), actor, link_id, response_id),
            ).rowcount
            row = connection.execute(
                "SELECT * FROM customer_portal_links WHERE id = ?",
                (link_id,),
            ).fetchone()
            if row is None or row["estimate_response_id"] != response_id:
                self.write_json({"error": "Portal approval response not found"}, status=HTTPStatus.NOT_FOUND)
                return
            if row["estimate_resolution_status"] == "applied" and status != "applied":
                self.write_json({"error": "An applied approval cannot be downgraded"}, status=HTTPStatus.CONFLICT)
                return
            if updated == 1:
                record_audit_event(
                    actor, f"estimate-approval-{status}", "customer-portal-link", link_id,
                    connection=connection,
                )
        self.write_json(customer_portal_link_record(row))

    def store_public_service_request(self) -> None:
        if not PUBLIC_BOOKING_ENABLED:
            self.write_json({"error": "Online booking is not enabled"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        client_ip = (self.headers.get("X-Forwarded-For", "").split(",")[0].strip() or self.client_address[0])
        now_timestamp = datetime.now(timezone.utc).timestamp()
        with PUBLIC_BOOKING_LOCK:
            attempts = [value for value in PUBLIC_BOOKING_ATTEMPTS.get(client_ip, []) if now_timestamp - value < PUBLIC_BOOKING_RATE_WINDOW_SECONDS]
            if len(attempts) >= PUBLIC_BOOKING_RATE_LIMIT:
                self.write_json({"error": "Too many requests. Please call the office."}, status=HTTPStatus.TOO_MANY_REQUESTS, require_auth=False)
                return
            attempts.append(now_timestamp)
            PUBLIC_BOOKING_ATTEMPTS[client_ip] = attempts
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if str(payload.get("website", "")).strip():  # Honeypot; never reveal the rejection reason.
            self.write_json({"accepted": True}, status=HTTPStatus.ACCEPTED, require_auth=False)
            return
        customer_name = str(payload.get("customerName") or "").strip()
        phone = str(payload.get("phone") or "").strip()
        email = normalize_email(payload.get("email") if isinstance(payload.get("email"), str) else None)
        address = str(payload.get("address") or "").strip()
        summary = str(payload.get("summary") or "").strip()
        service_type = str(payload.get("requestedServiceType") or "service").strip().lower()
        urgency = str(payload.get("urgency") or "normal").strip().lower()
        preferred_date = str(payload.get("preferredDate") or "").strip() or None
        if not bool(payload.get("contactConsent")):
            self.write_json({"error": "Contact consent is required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if not customer_name or (not phone and not email) or not summary:
            self.write_json({"error": "Name, phone or email, and service request are required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if len(customer_name) > 120 or len(phone) > 40 or len(email) > 254 or len(address) > 300 or len(summary) > 2000:
            self.write_json({"error": "Request contains fields that are too long"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if service_type not in {"service", "estimate", "install", "maintenance"} or urgency not in {"normal", "priority", "emergency"}:
            self.write_json({"error": "Unsupported request type"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        request_id, created_at = str(uuid.uuid4()), utc_now()
        with db() as connection:
            connection.execute(
                """
                INSERT INTO public_service_requests(
                    id, customer_name, phone, email, address, requested_service_type,
                    urgency, summary, preferred_date, created_at, claimed_at, claimed_by,
                    source, customer_account_id
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, 'website', NULL)
                """,
                (request_id, customer_name, phone or None, email or None, address or None, service_type, urgency, summary, preferred_date, created_at),
            )
        self.write_json({"accepted": True, "requestID": request_id}, status=HTTPStatus.ACCEPTED, require_auth=False)

    def claim_public_service_request(self, request_id: str) -> None:
        if not request_id or len(request_id) > 80:
            self.write_json({"error": "Invalid request ID"}, status=HTTPStatus.BAD_REQUEST)
            return
        principal = self.principal() or {}
        with db() as connection:
            result = connection.execute(
                "UPDATE public_service_requests SET claimed_at = ?, claimed_by = ? WHERE id = ? AND claimed_at IS NULL",
                (utc_now(), principal.get("email"), request_id),
            )
        if result.rowcount == 1:
            record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "claim", "service-request", request_id)
        self.write_json({"claimed": result.rowcount == 1, "id": request_id})

    # --- Customer self-service accounts --------------------------------
    #
    # A customer_session is a distinct token namespace from staff auth_sessions.
    # customer_principal() is never consulted by principal(), and no customer
    # route below ever calls principal(), require_admin(), or any other
    # staff gate: a customer bearer token simply cannot satisfy them.

    def serve_customer_account_portal(self) -> None:
        if not CUSTOMER_ACCOUNTS_ENABLED:
            self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        if customer_accounts_origin() is None or not EMAIL_PROVIDER_API_KEY or not EMAIL_FROM_ADDRESS:
            self.write_json({"error": "Customer sign-in is unavailable"},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        body = CUSTOMER_ACCOUNT_PORTAL_HTML.encode("utf-8")
        self.send_response(HTTPStatus.OK)
        self.send_cors_headers()
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(body)

    def customer_principal(self) -> sqlite3.Row | None:
        authorization = self.headers.get("Authorization", "").strip()
        if not authorization.startswith("Bearer "):
            return None
        token = authorization.removeprefix("Bearer ").strip()
        with db() as connection:
            return customer_accounts.session_account(connection, token=token)

    def require_customer_session(self) -> sqlite3.Row | None:
        if not CUSTOMER_ACCOUNTS_ENABLED:
            self.write_json({"error": "Not found"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return None
        account = self.customer_principal()
        if account is None:
            self.write_json({"error": "Sign in again"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
            return None
        return account

    def request_customer_magic_link(self) -> None:
        if not CUSTOMER_ACCOUNTS_ENABLED:
            self.write_json({"error": "Customer accounts are not enabled"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        # X-Forwarded-For is caller-controlled unless a trusted edge explicitly
        # rewrites it. The socket peer is the only address this server can trust.
        client_ip = self.client_address[0]
        now_timestamp = datetime.now(timezone.utc).timestamp()
        with CUSTOMER_ACCOUNTS_LOCK:
            for key, values in list(CUSTOMER_ACCOUNTS_ATTEMPTS.items()):
                recent = [value for value in values if now_timestamp - value < CUSTOMER_ACCOUNTS_RATE_WINDOW_SECONDS]
                if recent:
                    CUSTOMER_ACCOUNTS_ATTEMPTS[key] = recent
                else:
                    del CUSTOMER_ACCOUNTS_ATTEMPTS[key]
            attempts = [
                value for value in CUSTOMER_ACCOUNTS_ATTEMPTS.get(client_ip, [])
                if now_timestamp - value < CUSTOMER_ACCOUNTS_RATE_WINDOW_SECONDS
            ]
            if len(attempts) >= CUSTOMER_ACCOUNTS_RATE_LIMIT or (
                client_ip not in CUSTOMER_ACCOUNTS_ATTEMPTS
                and len(CUSTOMER_ACCOUNTS_ATTEMPTS) >= CUSTOMER_ACCOUNTS_MAX_CLIENT_BUCKETS
            ):
                self.write_json({"error": "Too many requests. Please try again later."}, status=HTTPStatus.TOO_MANY_REQUESTS, require_auth=False)
                return
            attempts.append(now_timestamp)
            CUSTOMER_ACCOUNTS_ATTEMPTS[client_ip] = attempts
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if str(payload.get("website", "")).strip():  # Honeypot; never reveal the rejection reason.
            self.write_json({"accepted": True}, status=HTTPStatus.ACCEPTED, require_auth=False)
            return
        email = customer_accounts.normalized_email(payload.get("email") if isinstance(payload.get("email"), str) else None)
        name = str(payload.get("name") or "").strip()
        phone = str(payload.get("phone") or "").strip() or None
        if not customer_accounts.is_valid_email(email) or not name:
            self.write_json({"error": "A name and valid email are required"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        if len(name) > customer_accounts.MAX_NAME_LENGTH or (phone and len(phone) > customer_accounts.MAX_PHONE_LENGTH):
            self.write_json({"error": "Request contains fields that are too long"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        origin = customer_accounts_origin()
        if origin is None or not EMAIL_PROVIDER_API_KEY or not EMAIL_FROM_ADDRESS:
            self.write_json({"error": "Sign-in email is unavailable. Please try again later."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        with db() as connection:
            account_id = customer_accounts.create_or_reuse_account(connection, email=email, name=name, phone=phone)
            token = customer_accounts.issue_magic_link(connection, account_id=account_id)
        try:
            sent = transactional_email.send_transactional_email(
                api_key=EMAIL_PROVIDER_API_KEY,
                from_address=EMAIL_FROM_ADDRESS,
                to_address=email,
                subject="Sign in to your GunnAire account",
                text_body=f"Use this link to sign in. It expires in {customer_accounts.MAGIC_LINK_TTL_MINUTES} minutes:\n\n{origin}/account/verify?token={token}",
            )
        except Exception:
            sent = False
        if not sent:
            # A lost provider response cannot prove whether Postmark accepted
            # the message. Keep the short-lived link usable if it arrives.
            self.write_json({"error": "Sign-in email delivery could not be confirmed. If a link arrives, it will work; otherwise try again."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        # Always the same generic response, regardless of whether the account
        # already existed or the email actually sent, so this endpoint cannot
        # be used to enumerate registered customers.
        self.write_json({"accepted": True}, status=HTTPStatus.ACCEPTED, require_auth=False)

    def consume_customer_magic_link(self) -> None:
        if not CUSTOMER_ACCOUNTS_ENABLED:
            self.write_json({"error": "Customer accounts are not enabled"}, status=HTTPStatus.NOT_FOUND, require_auth=False)
            return
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        token = str(payload.get("token") or "").strip()
        with db() as connection:
            account_id = customer_accounts.consume_magic_link(connection, token=token)
            if account_id is None:
                self.write_json({"error": "This link is invalid or has expired"}, status=HTTPStatus.UNAUTHORIZED, require_auth=False)
                return
            session_token = customer_accounts.issue_session(connection, account_id=account_id)
        self.write_json({"sessionToken": session_token}, status=HTTPStatus.OK, require_auth=False)

    def serve_customer_account(self) -> None:
        account = self.require_customer_session()
        if account is None:
            return
        self.write_json({"account": customer_accounts.account_record(account)}, require_auth=False)

    def serve_customer_invoices(self) -> None:
        account = self.require_customer_session()
        if account is None:
            return
        quickbooks_customer_id = account["linked_customer_quickbooks_id"]
        if not quickbooks_customer_id:
            self.write_json({"invoices": []}, require_auth=False)
            return
        with db() as connection:
            grant = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
        if grant is None or (
            account["linked_customer_quickbooks_realm_id"] != grant["realm_id"]
            or account["linked_customer_quickbooks_environment"] != grant["environment"]
        ):
            self.write_json({"error": "Invoices are unavailable. Please contact GunnAire."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        try:
            bearer = qbo_authorized_bearer(
                {
                    "realm_id": grant["realm_id"],
                    "environment": grant["environment"],
                    "grant_fingerprint": payment_attempts.grant_fingerprint(grant),
                },
                audit_actor="system:customer-portal",
            )
        except payment_attempts.AttemptError:
            self.write_json({"error": "Invoices are unavailable. Please contact GunnAire."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        try:
            verified = customer_accounts.verify_customer_quickbooks_identity(
                quickbooks_customer_id=quickbooks_customer_id, account_email=account["email"],
                realm_id=grant["realm_id"], environment=grant["environment"], bearer=bearer,
                transport=qbo_payment_read_transport, request_factory=urllib.request.Request,
            )
            if not verified:
                self.write_json({"error": "Invoices need GunnAire account review."},
                                status=HTTPStatus.CONFLICT, require_auth=False)
                return
            invoices = customer_accounts.fetch_customer_invoices(
                quickbooks_customer_id=quickbooks_customer_id,
                realm_id=grant["realm_id"], environment=grant["environment"], bearer=bearer,
                transport=qbo_payment_read_transport, request_factory=urllib.request.Request,
            )
        except payment_attempts.AttemptError:
            self.write_json({"error": "Invoices are unavailable. Please contact GunnAire."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        with db() as connection:
            current_grant = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
            current_account = connection.execute("SELECT * FROM customer_accounts WHERE id = ?", (account["id"],)).fetchone()
        if (
            current_grant is None
            or payment_attempts.grant_fingerprint(current_grant) != payment_attempts.grant_fingerprint(grant)
            or current_account is None
            or current_account["linked_customer_quickbooks_id"] != quickbooks_customer_id
            or current_account["linked_customer_quickbooks_realm_id"] != grant["realm_id"]
            or current_account["linked_customer_quickbooks_environment"] != grant["environment"]
        ):
            self.write_json({"error": "Invoices are unavailable. Please contact GunnAire."},
                            status=HTTPStatus.SERVICE_UNAVAILABLE, require_auth=False)
            return
        self.write_json({"invoices": invoices}, require_auth=False)

    def create_customer_service_request(self) -> None:
        account = self.require_customer_session()
        if account is None:
            return
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        fields, error = customer_accounts.validate_service_request_fields(payload)
        if error is not None:
            self.write_json({"error": error}, status=HTTPStatus.BAD_REQUEST, require_auth=False)
            return
        with db() as connection:
            request_id = customer_accounts.store_customer_service_request(
                connection,
                account=account,
                summary=fields["summary"],
                address=fields["address"],
                requested_service_type=fields["requestedServiceType"],
                urgency=fields["urgency"],
                preferred_date=fields["preferredDate"],
            )
        notify_admins_of_customer_service_request(request_id=request_id, account_email=account["email"])
        self.write_json({"accepted": True, "requestID": request_id}, status=HTTPStatus.CREATED, require_auth=False)

    def list_customer_accounts(self) -> None:
        with db() as connection:
            accounts = customer_accounts.pending_accounts(connection)
        self.write_json({"customerAccounts": accounts})

    def get_customer_account(self, account_id: str) -> None:
        try:
            account_id = str(uuid.UUID(account_id))
        except ValueError:
            self.write_json({"error": "Invalid account ID"}, status=HTTPStatus.BAD_REQUEST)
            return
        with db() as connection:
            account = connection.execute("SELECT * FROM customer_accounts WHERE id = ?", (account_id,)).fetchone()
        if account is None:
            self.write_json({"error": "Customer account not found"}, status=HTTPStatus.NOT_FOUND)
            return
        self.write_json({"customerAccount": customer_accounts.account_record(account)})

    def link_customer_account(self, account_id: str) -> None:
        if not account_id or len(account_id) > 80:
            self.write_json({"error": "Invalid account ID"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        customer_id = str(payload.get("customerID") or "").strip()
        quickbooks_id = str(payload.get("quickBooksID") or "").strip() or None
        if not customer_id:
            self.write_json({"error": "customerID is required"}, status=HTTPStatus.BAD_REQUEST)
            return
        realm_id = None
        environment = None
        with db() as connection:
            account = connection.execute("SELECT * FROM customer_accounts WHERE id = ?", (account_id,)).fetchone()
        if account is None:
            self.write_json({"error": "Customer account not found"}, status=HTTPStatus.NOT_FOUND)
            return
        if account["link_status"] != "pending":
            if customer_accounts.link_matches(account, customer_id=customer_id, quickbooks_id=quickbooks_id):
                self.write_json({"customerAccount": customer_accounts.account_record(account)})
            else:
                self.write_json({"error": "Customer account is already linked"}, status=HTTPStatus.CONFLICT)
            return
        if quickbooks_id:
            if customer_accounts.QBO_INVOICE_ID_PATTERN.fullmatch(quickbooks_id) is None:
                self.write_json({"error": "Invalid QuickBooks customer ID"}, status=HTTPStatus.BAD_REQUEST)
                return
            with db() as connection:
                grant = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
            if grant is None:
                self.write_json({"error": "QuickBooks customer verification is unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
                return
            try:
                bearer = qbo_authorized_bearer({
                    "realm_id": grant["realm_id"], "environment": grant["environment"],
                    "grant_fingerprint": payment_attempts.grant_fingerprint(grant),
                }, audit_actor="system:customer-account-link")
                verified = customer_accounts.verify_customer_quickbooks_identity(
                    quickbooks_customer_id=quickbooks_id, account_email=account["email"],
                    realm_id=grant["realm_id"], environment=grant["environment"], bearer=bearer,
                    transport=qbo_payment_read_transport, request_factory=urllib.request.Request,
                )
            except payment_attempts.AttemptError:
                self.write_json({"error": "QuickBooks customer verification is unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
                return
            if not verified:
                self.write_json({"error": "QuickBooks customer identity needs review"}, status=HTTPStatus.CONFLICT)
                return
            realm_id = grant["realm_id"]
            environment = grant["environment"]
        principal = self.principal() or {}
        with db() as connection:
            if quickbooks_id:
                current_grant = connection.execute("SELECT * FROM qbo_connections WHERE id=1").fetchone()
                if current_grant is None or payment_attempts.grant_fingerprint(current_grant) != payment_attempts.grant_fingerprint(grant):
                    self.write_json({"error": "QuickBooks connection changed. Please retry."}, status=HTTPStatus.CONFLICT)
                    return
            updated = customer_accounts.link_account(
                connection,
                account_id=account_id,
                customer_id=customer_id,
                quickbooks_id=quickbooks_id,
                quickbooks_realm_id=realm_id,
                quickbooks_environment=environment,
                actor_email=principal.get("email") if isinstance(principal.get("email"), str) else "unknown",
            )
            current = None if updated is not None else connection.execute(
                "SELECT * FROM customer_accounts WHERE id = ?", (account_id,)
            ).fetchone()
        if updated is None:
            if current is None:
                self.write_json({"error": "Customer account not found"}, status=HTTPStatus.NOT_FOUND)
            elif customer_accounts.link_matches(current, customer_id=customer_id, quickbooks_id=quickbooks_id):
                self.write_json({"customerAccount": customer_accounts.account_record(current)})
            else:
                self.write_json({"error": "Customer account is already linked"}, status=HTTPStatus.CONFLICT)
            return
        record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "link", "customer-account", account_id)
        self.write_json({"customerAccount": updated})

    def upsert_user(self) -> None:
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return

        email = normalize_email(payload.get("email") if isinstance(payload.get("email"), str) else None)
        role = payload.get("role") if isinstance(payload.get("role"), str) else "Standard"
        is_active = bool(payload.get("isActive", True))

        if not email.endswith("@gunnaire.com"):
            self.write_json({"error": "Only gunnaire.com users are allowed"}, status=HTTPStatus.BAD_REQUEST)
            return
        role_by_key = {
            "admin": "Admin",
            "standard": "Standard",
            "field technician": "Field Technician",
            "fieldtechnician": "Field Technician",
            "dispatcher": "Dispatcher",
            "accounting": "Accounting",
        }
        normalized_role = role_by_key.get(role.strip().lower())
        if normalized_role is None:
            self.write_json(
                {"error": "Role must be Admin, Standard, Field Technician, Dispatcher, or Accounting"},
                status=HTTPStatus.BAD_REQUEST,
            )
            return
        if email == PRIMARY_ADMIN_EMAIL:
            normalized_role = "Admin"
            is_active = True

        now = utc_now()
        with db() as connection:
            connection.execute(
                """
                INSERT INTO users(email, role, is_active, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(email) DO UPDATE SET
                    role = excluded.role,
                    is_active = excluded.is_active,
                    updated_at = excluded.updated_at
                """,
                (email, normalized_role, 1 if is_active else 0, now, now),
            )
            row = connection.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
        principal = self.principal() or {}
        record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "upsert", "user", email)
        self.write_json(user_record(row), status=HTTPStatus.CREATED)

    def store_qbo_accounting_configuration(self) -> None:
        context = current_qbo_connection_context()
        if context is None:
            self.write_json({"error": "QuickBooks is not connected"}, status=HTTPStatus.CONFLICT)
            return
        try:
            payload = self.read_json()
            validated = validate_qbo_accounting_configuration(payload)
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self.write_json(
                {"error": "Choose valid QuickBooks sales, income, expense, Accounts Payable, bank, and credit-card mappings"},
                status=HTTPStatus.BAD_REQUEST,
            )
            return

        realm_id, environment = context
        principal = self.principal() or {}
        actor = principal.get("email") if isinstance(principal.get("email"), str) else ""
        updated_at = utc_now()
        with db() as connection:
            connection.execute(
                """
                INSERT INTO qbo_accounting_config(
                    realm_id, environment,
                    default_sales_item_ref, default_sales_item_name, default_sales_item_type,
                    default_income_account_ref, default_income_account_name, default_income_account_type,
                    default_expense_account_ref, default_expense_account_name, default_expense_account_type,
                    default_ap_account_ref, default_ap_account_name, default_ap_account_type,
                    default_bank_account_ref, default_bank_account_name, default_bank_account_type,
                    default_credit_card_account_ref, default_credit_card_account_name, default_credit_card_account_type,
                    updated_at, updated_by
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(realm_id, environment) DO UPDATE SET
                    default_sales_item_ref = excluded.default_sales_item_ref,
                    default_sales_item_name = excluded.default_sales_item_name,
                    default_sales_item_type = excluded.default_sales_item_type,
                    default_income_account_ref = excluded.default_income_account_ref,
                    default_income_account_name = excluded.default_income_account_name,
                    default_income_account_type = excluded.default_income_account_type,
                    default_expense_account_ref = excluded.default_expense_account_ref,
                    default_expense_account_name = excluded.default_expense_account_name,
                    default_expense_account_type = excluded.default_expense_account_type,
                    default_ap_account_ref = excluded.default_ap_account_ref,
                    default_ap_account_name = excluded.default_ap_account_name,
                    default_ap_account_type = excluded.default_ap_account_type,
                    default_bank_account_ref = excluded.default_bank_account_ref,
                    default_bank_account_name = excluded.default_bank_account_name,
                    default_bank_account_type = excluded.default_bank_account_type,
                    default_credit_card_account_ref = excluded.default_credit_card_account_ref,
                    default_credit_card_account_name = excluded.default_credit_card_account_name,
                    default_credit_card_account_type = excluded.default_credit_card_account_type,
                    updated_at = excluded.updated_at,
                    updated_by = excluded.updated_by
                """,
                (
                    realm_id,
                    environment,
                    validated["defaultSalesItemRef"],
                    validated["defaultSalesItemName"],
                    validated["defaultSalesItemType"],
                    validated["defaultIncomeAccountRef"],
                    validated["defaultIncomeAccountName"],
                    validated["defaultIncomeAccountType"],
                    validated["defaultExpenseAccountRef"],
                    validated["defaultExpenseAccountName"],
                    validated["defaultExpenseAccountType"],
                    validated["defaultAPAccountRef"],
                    validated["defaultAPAccountName"],
                    validated["defaultAPAccountType"],
                    validated["defaultBankAccountRef"],
                    validated["defaultBankAccountName"],
                    validated["defaultBankAccountType"],
                    validated["defaultCreditCardAccountRef"],
                    validated["defaultCreditCardAccountName"],
                    validated["defaultCreditCardAccountType"],
                    updated_at,
                    normalize_email(actor),
                ),
            )
            row = connection.execute(
                "SELECT * FROM qbo_accounting_config WHERE realm_id = ? AND environment = ?",
                (realm_id, environment),
            ).fetchone()
        record_audit_event(actor, "update", "qbo-accounting-config", realm_id)
        self.write_json(
            {
                "realmID": realm_id,
                "environment": environment,
                "configuration": qbo_accounting_configuration_record(row),
            }
        )

    @maintenance.operational
    def submit_supplier_connector_order(self) -> None:
        idempotency_key = self.headers.get("Idempotency-Key", "").strip()
        if SUPPLIER_CONNECTOR_IDEMPOTENCY_PATTERN.fullmatch(idempotency_key) is None:
            self.write_json(
                {"error": "A stable 16-128 character Idempotency-Key is required"},
                status=HTTPStatus.BAD_REQUEST,
            )
            return
        try:
            raw_payload = self.read_limited_body(SUPPLIER_CONNECTOR_MAX_REQUEST_BYTES)
            decoded = json.loads(raw_payload.decode("utf-8"))
            request = validate_supplier_order_request(decoded)
        except (ValueError, json.JSONDecodeError, UnicodeDecodeError):
            self.write_json(
                {"error": "Choose a valid supplier connector, purchase order, part, quantity, and USD cost"},
                status=HTTPStatus.BAD_REQUEST,
            )
            return

        connector_kind = str(request["connectorKind"])
        adapter = SUPPLIER_CONNECTOR_ADAPTERS.get(connector_kind)
        if adapter is None or adapter.kind != connector_kind:
            connector = next(
                record for record in supplier_connector_records() if record["kind"] == connector_kind
            )
            self.write_json(
                {
                    "error": "This supplier connector is not active. Complete provider onboarding and install the approved server adapter before submitting an order.",
                    "connector": connector,
                },
                status=HTTPStatus.CONFLICT,
            )
            return

        principal = self.principal() or {}
        actor = normalize_email(
            principal.get("email") if isinstance(principal.get("email"), str) else None
        )
        request_json = json.dumps(request, separators=(",", ":"), sort_keys=True)
        request_hash = hashlib.sha256(request_json.encode("utf-8")).hexdigest()
        now = utc_now()
        existing: sqlite3.Row | None = None
        try:
            with db() as connection:
                existing = connection.execute(
                    "SELECT * FROM supplier_order_attempts WHERE idempotency_key = ?",
                    (idempotency_key,),
                ).fetchone()
                if existing is not None and existing["request_hash"] != request_hash:
                    self.write_json(
                        {"error": "The Idempotency-Key is already bound to a different purchase order snapshot"},
                        status=HTTPStatus.CONFLICT,
                    )
                    return
                accepted_for_order = connection.execute(
                    """
                    SELECT * FROM supplier_order_attempts
                    WHERE purchase_order_id = ? AND status = 'accepted'
                    """,
                    (request["purchaseOrderID"],),
                ).fetchone()
                if accepted_for_order is not None and accepted_for_order["idempotency_key"] != idempotency_key:
                    self.write_json(
                        {"error": "This purchase order already has an accepted connector order"},
                        status=HTTPStatus.CONFLICT,
                    )
                    return
                if existing is None:
                    connection.execute(
                        """
                        INSERT INTO supplier_order_attempts(
                            idempotency_key, request_hash, purchase_order_id,
                            purchase_order_number, connector_kind, actor_email,
                            request_json, status, created_at, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, 'submitting', ?, ?)
                        """,
                        (
                            idempotency_key,
                            request_hash,
                            request["purchaseOrderID"],
                            request["purchaseOrderNumber"],
                            connector_kind,
                            actor,
                            request_json,
                            now,
                            now,
                        ),
                    )
        except sqlite3.IntegrityError:
            self.write_json(
                {"error": "This purchase order already has an active or accepted connector submission"},
                status=HTTPStatus.CONFLICT,
            )
            return

        if existing is not None and existing["status"] == "accepted":
            try:
                acceptance = supplier_order_acceptance_record(existing, replayed=True)
            except (ValueError, json.JSONDecodeError):
                self.write_json(
                    {"error": "The retained supplier acceptance cannot be reconciled safely"},
                    status=HTTPStatus.CONFLICT,
                )
                return
            self.write_json({"acceptance": acceptance})
            return
        if existing is not None and existing["status"] == "rejected":
            self.write_json(
                {"error": "The supplier definitively rejected this idempotent request; correct the purchase order before creating a new request"},
                status=HTTPStatus.CONFLICT,
            )
            return

        should_recover = existing is not None and existing["status"] == "unknown"
        if existing is not None and existing["status"] == "submitting":
            try:
                last_update = datetime.fromisoformat(str(existing["updated_at"]).replace("Z", "+00:00"))
            except ValueError:
                last_update = datetime.now(timezone.utc)
            if datetime.now(timezone.utc) - last_update.astimezone(timezone.utc) < timedelta(minutes=5):
                self.write_json(
                    {"error": "This supplier order is already being submitted"},
                    status=HTTPStatus.CONFLICT,
                )
                return
            should_recover = True
            with db() as connection:
                connection.execute(
                    "UPDATE supplier_order_attempts SET status = 'unknown', updated_at = ? WHERE idempotency_key = ?",
                    (utc_now(), idempotency_key),
                )

        try:
            if should_recover:
                adapter_response = adapter.recover_order(request, idempotency_key)
                if adapter_response is None:
                    record_audit_event(actor, "recovery-pending", "supplier-order", str(request["purchaseOrderID"]))
                    self.write_json(
                        {
                            "error": "The supplier outcome is still unknown. Check the supplier account or contact the branch before trying another order.",
                            "outcomeUnknown": True,
                        },
                        status=HTTPStatus.CONFLICT,
                    )
                    return
            else:
                adapter_response = adapter.submit_order(request, idempotency_key)
            acceptance = validate_supplier_order_acceptance(
                adapter_response,
                request,
                actor_email=actor if existing is None else str(existing["actor_email"]),
                idempotency_key=idempotency_key,
            )
        except SupplierConnectorFailure as error:
            result_status = "unknown" if error.outcome_unknown else "rejected"
            with db() as connection:
                connection.execute(
                    """
                    UPDATE supplier_order_attempts
                    SET status = ?, error_code = ?, updated_at = ?
                    WHERE idempotency_key = ?
                    """,
                    (result_status, error.code[:80], utc_now(), idempotency_key),
                )
            record_audit_event(
                actor,
                "outcome-unknown" if error.outcome_unknown else "rejected",
                "supplier-order",
                str(request["purchaseOrderID"]),
            )
            self.write_json(
                {
                    "error": error.safe_message,
                    "errorCode": error.code,
                    "outcomeUnknown": error.outcome_unknown,
                },
                status=HTTPStatus.BAD_GATEWAY if error.outcome_unknown else HTTPStatus.UNPROCESSABLE_ENTITY,
            )
            return
        except Exception:
            with db() as connection:
                connection.execute(
                    """
                    UPDATE supplier_order_attempts
                    SET status = 'unknown', error_code = 'adapter-exception', updated_at = ?
                    WHERE idempotency_key = ?
                    """,
                    (utc_now(), idempotency_key),
                )
            record_audit_event(actor, "outcome-unknown", "supplier-order", str(request["purchaseOrderID"]))
            self.write_json(
                {
                    "error": "The supplier response was interrupted. Check the supplier account before trying another order.",
                    "errorCode": "adapter-exception",
                    "outcomeUnknown": True,
                },
                status=HTTPStatus.BAD_GATEWAY,
            )
            return

        acceptance_json = json.dumps(acceptance, separators=(",", ":"), sort_keys=True)
        try:
            with db() as connection:
                connection.execute(
                    """
                    UPDATE supplier_order_attempts
                    SET status = 'accepted', acceptance_json = ?, error_code = NULL, updated_at = ?
                    WHERE idempotency_key = ?
                    """,
                    (acceptance_json, utc_now(), idempotency_key),
                )
        except sqlite3.IntegrityError:
            record_audit_event(actor, "duplicate-attention", "supplier-order", str(request["purchaseOrderID"]))
            self.write_json(
                {"error": "The supplier accepted an order that conflicts with another retained acceptance; stop and reconcile with the supplier"},
                status=HTTPStatus.CONFLICT,
            )
            return
        record_audit_event(actor, "submit", "supplier-order", str(request["purchaseOrderID"]))
        response_acceptance = dict(acceptance)
        response_acceptance["replayed"] = should_recover
        self.write_json(
            {"acceptance": response_acceptance},
            status=HTTPStatus.OK if should_recover else HTTPStatus.CREATED,
        )

    def exchange_qbo_authorization_code(self) -> None:
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        code = payload.get("code") if isinstance(payload.get("code"), str) else ""
        realm_id = payload.get("realmID") if isinstance(payload.get("realmID"), str) else ""
        environment = payload.get("environment") if isinstance(payload.get("environment"), str) else ""
        if not code.strip() or len(code) > 4096:
            self.write_json({"error": "Invalid authorization code"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", realm_id.strip()):
            self.write_json({"error": "Invalid QuickBooks company realm"}, status=HTTPStatus.BAD_REQUEST)
            return
        if environment.strip().lower() != QBO_ENVIRONMENT:
            self.write_json({"error": "QuickBooks environment does not match this backend"}, status=HTTPStatus.CONFLICT)
            return
        if not qbo_token_storage_is_configured():
            self.write_json({"error": "QuickBooks encrypted token storage is not configured"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        status, result = qbo_request(
            {"grant_type": "authorization_code", "code": code, "redirect_uri": QBO_REDIRECT_URI},
            QBO_TOKEN_ENDPOINT,
        )
        token_response = qbo_token_response(result)
        if status < 200 or status >= 300 or token_response is None:
            self.write_json({"error": "QuickBooks authorization exchange failed"}, status=HTTPStatus.BAD_GATEWAY)
            return
        now = utc_now()
        try:
            encrypted_refresh_token = encrypt_qbo_refresh_token(str(token_response["refreshToken"]))
        except RuntimeError:
            self.write_json({"error": "QuickBooks encrypted token storage is not configured"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        with db() as connection:
            connection.execute(
                """
                INSERT INTO qbo_connections(
                    id, realm_id, refresh_token_ciphertext, environment,
                    client_id_fingerprint, authorized_at, updated_at
                ) VALUES (1, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    realm_id = excluded.realm_id,
                    refresh_token_ciphertext = excluded.refresh_token_ciphertext,
                    environment = excluded.environment,
                    client_id_fingerprint = excluded.client_id_fingerprint,
                    authorized_at = excluded.authorized_at,
                    updated_at = excluded.updated_at
                """,
                (
                    realm_id.strip(),
                    encrypted_refresh_token,
                    QBO_ENVIRONMENT,
                    hashlib.sha256(QBO_CLIENT_ID.encode("utf-8")).hexdigest(),
                    now,
                    now,
                ),
            )
        principal = self.principal() or {}
        record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "authorize", "quickbooks")
        self.write_json(qbo_client_token_response(result))

    def refresh_qbo_access_token(self) -> None:
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return
        realm_id = payload.get("realmID") if isinstance(payload.get("realmID"), str) else ""
        environment = payload.get("environment") if isinstance(payload.get("environment"), str) else ""
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", realm_id.strip()) or environment.strip().lower() not in {"sandbox", "production"}:
            self.write_json({"error": "Invalid QuickBooks connection context"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not qbo_token_storage_is_configured():
            self.write_json({"error": "QuickBooks encrypted token storage is not configured"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        with db() as connection:
            connection_row = connection.execute(
                "SELECT * FROM qbo_connections WHERE id = 1"
            ).fetchone()
        if connection_row is None:
            self.write_json({"error": "QuickBooks is not connected"}, status=HTTPStatus.CONFLICT)
            return
        if not qbo_connection_matches(connection_row, realm_id.strip(), environment.strip().lower()):
            self.write_json({"error": "QuickBooks company or environment differs; reconnect QuickBooks"}, status=HTTPStatus.CONFLICT)
            return
        refresh_token = decrypt_qbo_refresh_token(connection_row["refresh_token_ciphertext"])
        if not refresh_token:
            self.write_json({"error": "QuickBooks stored authorization is unreadable; reconnect QuickBooks"}, status=HTTPStatus.CONFLICT)
            return
        status, result = qbo_request({"grant_type": "refresh_token", "refresh_token": refresh_token}, QBO_TOKEN_ENDPOINT)
        token_response = qbo_token_response(result)
        if status < 200 or status >= 300 or token_response is None:
            self.write_json({"error": "QuickBooks token refresh failed"}, status=HTTPStatus.BAD_GATEWAY)
            return
        try:
            encrypted_refresh_token = encrypt_qbo_refresh_token(str(token_response["refreshToken"]))
        except RuntimeError:
            self.write_json({"error": "QuickBooks encrypted token storage is not configured"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        principal = self.principal() or {}
        with db() as connection:
            # Compare the exact grant read before the network call. Reconnection,
            # revocation, or another rotation must never be overwritten by a
            # late refresh, even when the company and environment are unchanged.
            updated = connection.execute(
                """UPDATE qbo_connections SET refresh_token_ciphertext = ?, updated_at = ?
                   WHERE id = 1 AND realm_id = ? AND environment = ?
                     AND client_id_fingerprint = ? AND authorized_at = ?
                     AND refresh_token_ciphertext = ?""",
                (encrypted_refresh_token, utc_now(), connection_row["realm_id"],
                 connection_row["environment"], connection_row["client_id_fingerprint"],
                 connection_row["authorized_at"], connection_row["refresh_token_ciphertext"]),
            )
            if updated.rowcount != 1:
                self.write_json(
                    {"error": "QuickBooks connection changed during refresh; reopen the current connection"},
                    status=HTTPStatus.CONFLICT,
                )
                return
            record_audit_event(
                principal.get("email") if isinstance(principal.get("email"), str) else None,
                "refresh", "quickbooks", connection=connection,
            )
        self.write_json(qbo_client_token_response(result))

    def revoke_qbo_token(self) -> None:
        if not qbo_token_storage_is_configured():
            self.write_json({"error": "QuickBooks encrypted token storage is not configured"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        with db() as connection:
            connection_row = connection.execute(
                "SELECT * FROM qbo_connections WHERE id = 1"
            ).fetchone()
        if connection_row is None:
            self.write_json({"revoked": True})
            return
        token = decrypt_qbo_refresh_token(connection_row["refresh_token_ciphertext"])
        if not token:
            self.write_json({"error": "QuickBooks stored authorization is unreadable; reconnect QuickBooks"}, status=HTTPStatus.CONFLICT)
            return
        status, _ = qbo_request({"token": token}, QBO_REVOCATION_ENDPOINT)
        if status < 200 or status >= 300:
            self.write_json({"error": "QuickBooks token revocation failed"}, status=HTTPStatus.BAD_GATEWAY)
            return
        principal = self.principal() or {}
        with db() as connection:
            deleted = connection.execute(
                """DELETE FROM qbo_connections WHERE id = 1 AND realm_id = ? AND environment = ?
                   AND client_id_fingerprint = ? AND authorized_at = ? AND refresh_token_ciphertext = ?""",
                (connection_row["realm_id"], connection_row["environment"],
                 connection_row["client_id_fingerprint"], connection_row["authorized_at"],
                 connection_row["refresh_token_ciphertext"]),
            )
            if deleted.rowcount != 1:
                self.write_json(
                    {"error": "QuickBooks connection changed during revocation; review the current authorization in QuickBooks"},
                    status=HTTPStatus.CONFLICT,
                )
                return
            record_audit_event(
                principal.get("email") if isinstance(principal.get("email"), str) else None,
                "revoke", "quickbooks", connection=connection,
            )
        self.write_json({"revoked": True})

    def recover_document_upload(self, operation_id) -> None:
        # A versioned found=false response proves idempotency support. Older
        # servers return404, which new clients must never treat as safe to POST.
        original = self.principal()
        if not original:
            self.write_json({"error": "Document authorization is unavailable"}, status=HTTPStatus.FORBIDDEN)
            return
        with db() as connection:
            row = connection.execute("SELECT * FROM documents WHERE upload_operation_id=?", (operation_id,)).fetchone()
        envelope = {"schema": "document-upload-recovery-v1", "operationID": operation_id, "document": None}
        if row is None:
            self.write_json(envelope)
            return
        if row["upload_actor_email"] != original.get("email"):
            self.write_json({"error": "Upload operation belongs to another actor"}, status=HTTPStatus.CONFLICT)
            return
        if document_contains_financial_data(row) and not (self.has_maintenance_agreement_document_access() if document_is_maintenance_agreement(row) else self.has_billing_document_access()):
            self.write_json({"error": "Document access is required"}, status=HTTPStatus.FORBIDDEN)
            return
        slots = DOCUMENT_DOWNLOAD_SLOTS
        if not slots.acquire(blocking=False):
            self.write_json({"error": "Document recovery capacity is busy; retry later"}, status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        try:
            try:
                document_storage.content_proof(row)
                document_storage.verify_document(STORAGE_ROOT, row["stored_path"], expected_bytes=row["file_size_bytes"], expected_sha256=row["file_sha256"])
            except document_storage.DocumentReadError as error:
                self.write_json({"error": str(error)}, status=error.status)
                return
            self._principal = None
            self._principal_checked = False
            if self.principal() != original:
                self.write_json({"error": "Document access changed during recovery"}, status=HTTPStatus.FORBIDDEN)
                return
            envelope["document"] = document_record(row)
            self.write_json(envelope)
        finally:
            slots.release()

    def _replay_document_upload(self, operation_id, request_digest, original_principal) -> bool:
        if operation_id is None:
            return False
        with db() as connection:
            row = connection.execute("SELECT * FROM documents WHERE upload_operation_id=?", (operation_id,)).fetchone()
        if row is None:
            return False
        if row["upload_actor_email"] != original_principal.get("email") or row["upload_request_sha256"] != request_digest:
            self.write_json({"error": "Upload operation conflicts with its original request; retain the original for review"}, status=HTTPStatus.CONFLICT)
            return True
        try:
            document_storage.content_proof(row)
            document_storage.verify_document(STORAGE_ROOT, row["stored_path"], expected_bytes=row["file_size_bytes"], expected_sha256=row["file_sha256"])
        except document_storage.DocumentReadError as error:
            self.write_json({"error": str(error)}, status=error.status)
            return True
        self._principal = None
        self._principal_checked = False
        if self.principal() is None or self.principal() != original_principal:
            self.write_json({"error": "Document access changed during recovery"}, status=HTTPStatus.FORBIDDEN)
            return True
        self.write_json({"id": row["id"], "filename": row["filename"], "createdAt": row["created_at"],
                         "fileSizeBytes": row["file_size_bytes"], "fileSHA256": row["file_sha256"]}, status=HTTPStatus.CREATED)
        return True

    def store_document(self) -> None:
        # Refuse excess work before reading its body; never queue large bodies
        # in application memory. Keep slots through storage and response cleanup.
        slots = DOCUMENT_UPLOAD_SLOTS
        if not slots.acquire(blocking=False):
            self.write_json({"error": "Document upload capacity is busy; retry later"},
                            status=HTTPStatus.SERVICE_UNAVAILABLE)
            return
        try:
            DOCUMENT_UPLOAD_ALLOCATOR.run(self._store_document)
        finally:
            slots.release()

    def _store_document(self) -> None:
        # Base64 adds roughly one third overhead. Reject oversized declared
        # requests before reading them into memory, then verify the decoded size.
        declared_length = self.headers.get("Content-Length", "0")
        try:
            if int(declared_length) > ((MAX_DOCUMENT_BYTES * 4) // 3) + 8192:
                self.write_json({"error": "Document exceeds the configured upload limit"}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
                return
        except ValueError:
            self.write_json({"error": "Invalid Content-Length"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            payload = self.read_json(maximum_bytes=((MAX_DOCUMENT_BYTES + 2) // 3) * 4 + 8192, release_raw_before_parse=True)
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return

        operation_id = None
        if "operationID" in payload:
            try:
                raw_operation = payload["operationID"]
                if not isinstance(raw_operation, str) or len(raw_operation) != 36:
                    raise ValueError()
                operation_id = str(uuid.UUID(raw_operation))
                if operation_id != raw_operation.lower():
                    raise ValueError()
            except (ValueError, AttributeError):
                self.write_json({"error": "operationID must be a canonical UUID"}, status=HTTPStatus.BAD_REQUEST)
                return

        filename = safe_filename(str(payload.get("filename") or "upload.bin"))
        content_type = str(payload.get("contentType") or "application/octet-stream")
        if not document_storage.header_text(filename, 255) or filename.startswith(".") or not document_storage.content_type(content_type):
            self.write_json({"error": "Use a safe filename and content type"}, status=HTTPStatus.BAD_REQUEST)
            return
        kind = safe_filename(str(payload.get("kind") or "document")).lower()
        if kind in {".", ".."} or not document_storage.header_text(kind, 255):
            self.write_json({"error": "Use a document kind that names a storage directory"}, status=HTTPStatus.BAD_REQUEST)
            return
        data_base64 = payload.pop("dataBase64", None)
        if not isinstance(data_base64, str) or not data_base64:
            self.write_json({"error": "Missing dataBase64"}, status=HTTPStatus.BAD_REQUEST)
            return

        try:
            data = document_upload_encoding.decode_base64(data_base64)
        except ValueError:
            self.write_json({"error": "Invalid base64 document data"}, status=HTTPStatus.BAD_REQUEST)
            return
        # The encoded body is not needed by metadata, proof or storage. Keeping
        # it here overlaps a 4/3-size string with decoded bytes and file readers.
        del data_base64
        if len(data) > MAX_DOCUMENT_BYTES:
            self.write_json({"error": "Document exceeds the configured upload limit"}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
            return

        references = {}
        for payload_key, column_name in (
            ("serviceCallID", "service_call_id"),
            ("invoiceID", "invoice_id"),
            ("estimateID", "estimate_id"),
            ("maintenanceContractID", "maintenance_contract_id"),
            ("customerEquipmentID", "customer_equipment_id"),
        ):
            value = payload.get(payload_key) if isinstance(payload.get(payload_key), str) else None
            if value is not None and len(value.strip()) > 80:
                self.write_json({"error": f"{payload_key} is too long"}, status=HTTPStatus.BAD_REQUEST)
                return
            references[column_name] = value.strip() if value and value.strip() else None
        service_call_id = references["service_call_id"]
        invoice_id = references["invoice_id"]
        estimate_id = references["estimate_id"]
        maintenance_contract_id = references["maintenance_contract_id"]
        customer_equipment_id = references["customer_equipment_id"]
        if maintenance_contract_id is not None:
            try:
                maintenance_contract_id = str(uuid.UUID(maintenance_contract_id))
            except ValueError:
                self.write_json({"error": "maintenanceContractID must be a UUID"}, status=HTTPStatus.BAD_REQUEST)
                return
        is_maintenance_agreement = bool(
            maintenance_contract_id or kind == "maintenance_agreement"
        )
        is_other_financial_document = bool(invoice_id or estimate_id or kind in {
            "invoice", "estimate", "payment", "receipt", "bill", "financial",
            "credit", "statement", "transaction",
        })
        if is_maintenance_agreement and not self.has_maintenance_agreement_document_access():
            self.write_json(
                {"error": "Service agreement document access is required"},
                status=HTTPStatus.FORBIDDEN,
            )
            return
        if is_other_financial_document and not self.has_billing_document_access():
            self.write_json(
                {"error": "Financial access is required to store billing documents"},
                status=HTTPStatus.FORBIDDEN,
            )
            return
        equipment_name = str(payload.get("equipmentName") or "").strip() or None
        customer_name = payload.get("customerName") if isinstance(payload.get("customerName"), str) else None
        if (equipment_name and len(equipment_name) > 300) or (customer_name and len(customer_name) > 300):
            self.write_json({"error": "Document metadata is too long"}, status=HTTPStatus.BAD_REQUEST)
            return
        # Do not create a file until every request field has been accepted.
        original_principal = self.principal()
        if original_principal is None or not isinstance(original_principal.get("email"), str):
            self.write_json({"error": "Document authorization is unavailable"}, status=HTTPStatus.FORBIDDEN)
            return
        file_digest = hashlib.sha256(data).hexdigest()
        request_digest = hashlib.sha256(json.dumps({
            "filename": filename, "contentType": content_type, "kind": kind,
            "serviceCallID": service_call_id, "invoiceID": invoice_id, "estimateID": estimate_id,
            "maintenanceContractID": maintenance_contract_id, "customerEquipmentID": customer_equipment_id,
            "equipmentName": equipment_name, "customerName": customer_name,
            "fileSizeBytes": len(data), "fileSHA256": file_digest,
        }, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        if self._replay_document_upload(operation_id, request_digest, original_principal):
            return
        try:
            with document_upload_storage.Admission(db, STORAGE_ROOT, DB_PATH) as admission:
                # Another process may have committed while this request was
                # waiting for storage admission. Replay before reserving bytes.
                if self._replay_document_upload(operation_id, request_digest, original_principal):
                    return
                reservation = admission.reserve(operation_id, original_principal['email'], request_digest, len(data), file_digest)
                document_id = reservation['id']
                destination = admission.prepare(reservation, data)
                document_storage.verify_document(STORAGE_ROOT, destination, expected_bytes=len(data), expected_sha256=file_digest)
                self._principal = None
                self._principal_checked = False
                if self.principal() is None or self.principal() != original_principal:
                    self.write_json({"error": "Document access changed during upload"}, status=HTTPStatus.FORBIDDEN)
                    return
                created_at = utc_now()
                try:
                    with db() as connection:
                        admission.validate(reservation)
                        connection.execute(
                            """
                            INSERT INTO documents(
                                id, filename, content_type, kind, service_call_id, invoice_id, estimate_id,
                                maintenance_contract_id, customer_equipment_id, equipment_name, customer_name,
                                stored_path, created_at, file_size_bytes, file_sha256, upload_operation_id, upload_actor_email, upload_request_sha256
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """,
                            (
                                document_id,
                                filename,
                                content_type,
                                kind,
                                service_call_id,
                                invoice_id,
                                estimate_id,
                                maintenance_contract_id,
                                customer_equipment_id,
                                equipment_name,
                                customer_name,
                                str(destination),
                                created_at,
                                len(data),
                                file_digest,
                                operation_id,
                                original_principal["email"] if operation_id else None,
                                request_digest if operation_id else None,
                            ),
                        )
                        admission.complete(reservation, connection)
                except sqlite3.IntegrityError:
                    # Preserve ledger-owned bytes if a non-cooperating older
                    # writer won. Never sweep uncertain files during rollout.
                    if self._replay_document_upload(operation_id, request_digest, original_principal):
                        return
                    raise
        except (document_upload_storage.StorageAdmissionError, document_storage.DocumentReadError, OSError, sqlite3.Error) as error:
            status = error.status if isinstance(error, document_upload_storage.StorageAdmissionError) else HTTPStatus.SERVICE_UNAVAILABLE
            self.write_json({"error": str(error) if isinstance(error, document_upload_storage.StorageAdmissionError) else "Company document storage is unavailable"}, status=status)
            return

        principal = self.principal() or {}
        record_audit_event(principal.get("email") if isinstance(principal.get("email"), str) else None, "upload", "document", document_id)

        self.write_json(
            {
                "id": document_id,
                "filename": filename,
                "createdAt": created_at,
                "fileSizeBytes": len(data),
                "fileSHA256": hashlib.sha256(data).hexdigest(),
            },
            status=HTTPStatus.CREATED,
        )

    def create_field_payment_assignment(self) -> None:
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return

        invoice_id = str(payload.get("invoiceID") or "").strip()
        customer_name = str(payload.get("customerName") or "").strip()
        assigned_to = normalize_email(payload.get("assignedTo") if isinstance(payload.get("assignedTo"), str) else None)
        try:
            amount = float(payload.get("amount"))
        except (TypeError, ValueError):
            self.write_json({"error": "Assignment amount must be numeric"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not invoice_id or not customer_name or not assigned_to:
            self.write_json({"error": "Invoice, customer, and assigned technician are required"}, status=HTTPStatus.BAD_REQUEST)
            return
        if amount <= 0 or amount > 1_000_000:
            self.write_json({"error": "Assignment amount must be greater than zero and within the approved limit"}, status=HTTPStatus.BAD_REQUEST)
            return

        principal = self.principal() or {}
        assigned_by = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        with db() as connection:
            technician = connection.execute(
                "SELECT role, is_active FROM users WHERE email = ?",
                (assigned_to,),
            ).fetchone()
            if technician is None or not bool(technician["is_active"]) or technician["role"] != "Field Technician":
                self.write_json({"error": "Assignments must target an active field technician"}, status=HTTPStatus.BAD_REQUEST)
                return
            existing = connection.execute(
                """
                SELECT * FROM field_payment_assignments
                WHERE invoice_id = ? AND status IN ('pending', 'accepted')
                ORDER BY created_at DESC LIMIT 1
                """,
                (invoice_id,),
            ).fetchone()
            if existing is not None:
                if existing["assigned_to"] != assigned_to:
                    self.write_json(
                        {"error": f"This invoice already has an active collection task assigned to {existing['assigned_to']}"},
                        status=HTTPStatus.CONFLICT,
                    )
                    return
                self.write_json(
                    {"assignment": field_payment_assignment_record(existing), "idempotentReplay": True},
                    status=HTTPStatus.OK,
                )
                return
            assignment_id = str(uuid.uuid4())
            created_at = utc_now()
            connection.execute(
                """
                INSERT INTO field_payment_assignments(
                    id, invoice_id, customer_name, amount, assigned_to, assigned_by, status, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, 'pending', ?)
                """,
                (assignment_id, invoice_id, customer_name, amount, assigned_to, assigned_by, created_at),
            )
            row = connection.execute(
                "SELECT * FROM field_payment_assignments WHERE id = ?", (assignment_id,)
            ).fetchone()
        record_audit_event(assigned_by, "assign", "field-payment", assignment_id)
        try:
            queue_staff_push_event(
                event_key=f"field-payment-assignment:{assignment_id}",
                recipient_email=assigned_to,
                category="field-payment-assignment",
                route="paymentCollection",
                record_id=invoice_id,
            )
        except (ValueError, sqlite3.Error):
            # Assignment creation is authoritative and must remain available when
            # the optional alert path is unavailable. Readiness surfaces backlog
            # and storage failures without disclosing job/payment details.
            pass
        self.write_json({"assignment": field_payment_assignment_record(row)}, status=HTTPStatus.CREATED)

    def accept_field_payment_assignment(self, assignment_id: str) -> None:
        if not re.fullmatch(r"[0-9a-fA-F-]{36}", assignment_id):
            self.write_json({"error": "Invalid field collection assignment"}, status=HTTPStatus.BAD_REQUEST)
            return
        principal = self.principal() or {}
        email = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        role = principal.get("role")
        with db() as connection:
            row = connection.execute(
                "SELECT * FROM field_payment_assignments WHERE id = ?", (assignment_id,)
            ).fetchone()
            if row is None:
                self.write_json({"error": "Field collection assignment not found"}, status=HTTPStatus.NOT_FOUND)
                return
            can_accept = role in {"Admin", "Accounting", "Dispatcher"} or row["assigned_to"] == email
            if not can_accept:
                self.write_json({"error": "This collection assignment belongs to another technician"}, status=HTTPStatus.FORBIDDEN)
                return
            if row["status"] == "cancelled":
                self.write_json({"error": "This collection assignment was cancelled"}, status=HTTPStatus.CONFLICT)
                return
            if row["status"] == "completed":
                self.write_json({"error": "This collection assignment is already completed"}, status=HTTPStatus.CONFLICT)
                return
            if row["status"] == "pending":
                connection.execute(
                    "UPDATE field_payment_assignments SET status = 'accepted', accepted_at = ? WHERE id = ?",
                    (utc_now(), assignment_id),
                )
                row = connection.execute(
                    "SELECT * FROM field_payment_assignments WHERE id = ?", (assignment_id,)
                ).fetchone()
        record_audit_event(email, "accept", "field-payment", assignment_id)
        self.write_json({"assignment": field_payment_assignment_record(row)})

    def cancel_field_payment_assignment(self, assignment_id: str) -> None:
        if not re.fullmatch(r"[0-9a-fA-F-]{36}", assignment_id):
            self.write_json({"error": "Invalid field collection assignment"}, status=HTTPStatus.BAD_REQUEST)
            return
        principal = self.principal() or {}
        actor = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        with db() as connection:
            row = connection.execute(
                "SELECT * FROM field_payment_assignments WHERE id = ?", (assignment_id,)
            ).fetchone()
            if row is None:
                self.write_json({"error": "Field collection assignment not found"}, status=HTTPStatus.NOT_FOUND)
                return
            if row["status"] == "completed":
                self.write_json({"error": "Completed collection assignments cannot be cancelled"}, status=HTTPStatus.CONFLICT)
                return
            if row["status"] != "cancelled":
                connection.execute(
                    """
                    UPDATE field_payment_assignments
                    SET status = 'cancelled', cancelled_at = ?, cancelled_by = ?
                    WHERE id = ?
                    """,
                    (utc_now(), actor, assignment_id),
                )
                row = connection.execute(
                    "SELECT * FROM field_payment_assignments WHERE id = ?", (assignment_id,)
                ).fetchone()
        record_audit_event(actor, "cancel", "field-payment", assignment_id)
        self.write_json({"assignment": field_payment_assignment_record(row)})

    def handle_qbo_document_upload(self, parsed, *, method):
        if not self.require_application_session():
            return
        service = qbo_document_uploads.DocumentUploads(
            db, lambda context, authorize: DocumentQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
            ciphertext_revision=qbo_ciphertext_revision,
        )
        suffix = parsed.path.removeprefix("/api/qbo-document-uploads")
        parts = suffix[1:].split("/") if suffix.startswith("/") else []
        try:
            if method == "GET" and not suffix:
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True)
                if any(len(value) != 1 for value in query.values()):
                    raise ValueError()
                result = service.lookup(self._application_session_id, {key: value[0] for key, value in query.items()})
            elif method == "GET" and not parsed.query and (len(parts) == 1 or (len(parts) == 2 and parts[1] == "file")):
                result = service.read(self._application_session_id, parts[0], include_file=len(parts) == 2)
            elif method == "POST" and not parsed.query:
                maximum = qbo_document_uploads.MAX_BODY_BYTES if not suffix else 4096
                payload = qbo_change_capture.strict_json(self.read_limited_body(maximum).decode("utf-8"))
                if not suffix:
                    result = service.reserve(self._application_session_id, payload)
                elif len(parts) == 2 and isinstance(payload, dict):
                    if parts[1] in ("send", "cancel") and set(payload) == {"revision"}:
                        action = service.send if parts[1] == "send" else service.cancel
                        result = action(self._application_session_id, parts[0], payload["revision"])
                    elif parts[1] == "recover" and not payload:
                        result = service.recover(self._application_session_id, parts[0])
                    else:
                        raise ValueError()
                else:
                    raise ValueError()
            else:
                raise ValueError()
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeError, TypeError, OverflowError):
            self.write_json({"error": "Invalid original-file upload request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "The original file upload could not be verified. Keep the saved operation for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_qbo_change_capture(self, parsed, *, method):
        if not self.require_application_session():
            return
        capture = qbo_change_capture.ChangeCapture(
            db, lambda context, authorize: qbo_change_capture.ChangeCaptureQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        try:
            if method == "POST" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(4096).decode("utf-8"))
                result = capture.capture(self._application_session_id, payload)
            elif method == "GET":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True)
                if any(len(value) != 1 for value in query.values()):
                    raise ValueError()
                payload = {key: value[0] for key, value in query.items()}
                after_raw, through_raw = payload.pop("afterSequence", "0"), payload.pop("throughSequence", None)
                revision_raw = payload.pop("captureRevision", None)
                if any(value is not None and not re.fullmatch(r"0|[1-9][0-9]{0,18}", value)
                       for value in (after_raw, through_raw, revision_raw)):
                    raise ValueError()
                result = capture.read(self._application_session_id, payload, after=int(after_raw),
                                      through=int(through_raw) if through_raw is not None else None,
                                      expected_revision=int(revision_raw) if revision_raw is not None else None)
            else:
                raise ValueError()
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, OverflowError):
            self.write_json({"error": "Invalid accounting change capture request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Accounting history storage is unavailable. Keep the original cursor for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_qbo_link_review(self, parsed, *, method):
        if not self.require_application_session():
            return
        adopter = qbo_link_adoption.LinkAdopter(
            db, lambda context, authorize: BillingQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
            ciphertext_revision=qbo_ciphertext_revision,
        )
        session_id = self._application_session_id
        suffix = parsed.path.removeprefix("/api/qbo-link-reviews")
        parts = suffix[1:].split("/") if suffix.startswith("/") else []
        try:
            if method == "GET" and suffix in ("", "/context"):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True, max_num_fields=4)
                if any(len(value) != 1 for value in query.values()):
                    raise qbo_link_adoption.failure("invalid_query", "Choose one original review operation.", 400)
                query = {key: value[0] for key, value in query.items()}
                result = adopter.context(session_id, query) if suffix == "/context" else adopter.lookup(session_id, query)
            elif method == "GET" and len(parts) == 1 and not parsed.query:
                result = adopter.read(session_id, parts[0])
            elif method == "POST" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(1024 * 1024).decode("utf-8"))
                if not suffix:
                    result = adopter.preview(session_id, payload)
                elif len(parts) == 2 and parts[1] in ("confirm", "cancel") and isinstance(payload, dict) and set(payload) == {"revision"}:
                    result = adopter.decide(session_id, parts[0], payload["revision"], confirm=parts[1] == "confirm")
                else:
                    raise qbo_link_adoption.failure("invalid_request", "Choose confirm or cancel for the exact link review.", 400)
            else:
                raise qbo_link_adoption.failure("not_found", "Link review action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid link review request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Link review storage is unavailable. Keep the original operation for recovery.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_billing_publication(self, parsed, *, method):
        if not self.require_application_session():
            return
        publisher = billing_publications.BillingPublisher(
            db, lambda context, authorize: BillingQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        native = billing_native.NativeBilling(publisher)
        estimate_jobs = billing_estimate_queue()
        session_id = self._application_session_id
        assignments = parsed.path == "/api/job-billing-assignments"
        assignment_connection = parsed.path == "/api/job-billing-assignments/connection"
        suffix = parsed.path.removeprefix("/api/billing-publications")
        parts = suffix[1:].split("/") if suffix.startswith("/") else []
        try:
            if method == "GET" and (assignments or assignment_connection or not suffix or parts in (["context"], ["connection"])):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True)
                if any(len(value) != 1 for value in query.values()):
                    raise billing_publications.failure("invalid_query", "Choose one original job or billing document.", 400)
                query = {key: values[0] for key, values in query.items()}
                if assignment_connection:
                    result = publisher.assignments.connection(session_id, query)
                elif assignments:
                    result = publisher.assignments.read(session_id, query)
                elif parts == ["context"]:
                    result = native.context(session_id, query)
                elif parts == ["connection"]:
                    result = native.connection(session_id, query)
                else:
                    result = publisher.list_for_document(session_id, query)
            elif method == "GET" and len(parts) == 2 and parts[0] == "background-estimate" and not parsed.query:
                result = estimate_jobs.status(session_id, parts[1])
            elif method == "GET" and len(parts) == 1 and not parsed.query:
                result = native.proposal(session_id, parts[0])
            elif method == "POST" and not parsed.query:
                # Reject duplicate keys/nonfinite JSON before hashing a durable
                # intent; different decoders must not see different proposals.
                def unique_object(pairs):
                    result = {}
                    for key, value in pairs:
                        if key in result:
                            raise ValueError()
                        result[key] = value
                    return result

                def invalid_constant(value):
                    raise ValueError()

                payload = json.loads(self.read_limited_body(1024 * 1024).decode("utf-8"),
                                     object_pairs_hook=unique_object, parse_constant=invalid_constant)
                if assignments:
                    result = publisher.assignments.save(session_id, payload)
                elif parts == ["background-estimate"]:
                    result = estimate_jobs.enqueue(session_id, payload)
                    BILLING_ESTIMATE_WAKE_EVENT.set()
                elif not suffix:
                    result = publisher.publish(session_id, payload)
                elif parts == ["approve"] and isinstance(payload, dict) and set(payload) == {"proposal", "technicianEmail"}:
                    result = {"id": publisher.approve_draft(session_id, payload["proposal"], payload["technicianEmail"])}
                elif len(parts) == 2 and parts[1] == "approve":
                    result = native.approve_original(session_id, parts[0], payload)
                elif len(parts) == 2 and isinstance(payload, dict) and not payload:
                    identifier, action = parts
                    if action == "recover":
                        result = publisher.run(session_id, identifier)
                    elif action == "cancel":
                        result = publisher.cancel(session_id, identifier)
                    else:
                        raise billing_publications.failure("invalid_action", "Choose recover or cancel for the original attempt.", 400)
                elif len(parts) == 3 and parts[0] == "draft-grants" and parts[2] == "revoke" and isinstance(payload, dict) and not payload:
                    publisher.revoke_draft(session_id, parts[1])
                    result = {"id": payment_attempts.canonical_uuid(parts[1]), "revoked": True}
                else:
                    raise billing_publications.failure("invalid_request", "Use the supported billing action fields only.", 400)
            else:
                raise billing_publications.failure("not_found", "Billing action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid billing request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Billing storage is unavailable. Keep the original draft and attempt for review.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def google_connection_service(self):
        return google_connections.GoogleConnections(db, record_audit_event,
            client_id=GOOGLE_WEB_CLIENT_ID, client_secret=GOOGLE_WEB_CLIENT_SECRET,
            redirect_uri=GOOGLE_WEB_REDIRECT_URI, encryption_key=GOOGLE_TOKEN_ENCRYPTION_KEY,
            allowed_domain=GOOGLE_ALLOWED_DOMAIN, keyring_configuration=GOOGLE_STORAGE_KEYRING)

    def google_mail_service(self):
        return google_mail.GoogleMail(self.google_connection_service())

    def handle_billing_pdf_archive(self, parsed, *, method):
        if not self.require_application_session():
            return
        try:
            is_artifact = parsed.path == "/api/google/drive/billing-pdf-intents/artifact"
            if method == "GET":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, max_num_fields=14)
                if any(len(values) != 1 for values in query.values()):
                    raise billing_pdf_archive_routes.RouteFailure("invalid_request", 400,
                        "Review the PDF archive request.")
                payload = {key: values[0] for key, values in query.items()}
            else:
                if parsed.query:
                    raise billing_pdf_archive_routes.RouteFailure("invalid_request", 400,
                        "Review the PDF archive request.")
                maximum = ((billing_pdf_artifacts.MAX_PDF_BYTES * 4) // 3) + 8192 if is_artifact else 8192
                payload = google_connections.strict_json(self.read_limited_body(maximum).decode("utf-8"))
            service = billing_pdf_archive_routes.BillingPDFArchiveRoutes(
                db, self.google_connection_service(), primary_admin_email=PRIMARY_ADMIN_EMAIL,
                container_id=CLOUDKIT_CONTAINER_ID,
                ledger=billing_pdf_archive_ledger.BillingPDFArchiveLedger(DB_PATH),
                artifacts=billing_pdf_artifacts.BillingPDFArtifactStore(STORAGE_ROOT))
            if is_artifact:
                if method == "POST":
                    encoded = payload.pop("dataBase64", None) if isinstance(payload, dict) else None
                    if not isinstance(encoded, str):
                        raise billing_pdf_archive_routes.RouteFailure("invalid_request", 400,
                            "PDF bytes are required.")
                    try:
                        content = base64.b64decode(encoded, validate=True)
                    except (ValueError, binascii.Error):
                        raise billing_pdf_archive_routes.RouteFailure("invalid_request", 400,
                            "PDF bytes are invalid.") from None
                    result = service.artifact(method, payload, self._application_session_id, content)
                    self.write_json(result)
                else:
                    result = service.artifact(method, payload, self._application_session_id)
                    self.write_media_bytes(result, "application/pdf", "GunnAire-Billing-Document.pdf")
                return
            result = service.dispatch(method, parsed.path, payload, self._application_session_id)
            self.write_json(result)
        except billing_pdf_archive_routes.RouteFailure as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except google_connections.ConnectionError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, KeyError, AttributeError, RecursionError):
            self.write_json({"error": "Review the PDF archive request.", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "PDF archive storage is unavailable. Keep the original request for recovery.",
                             "code": "storage_unavailable"}, status=503)

    def handle_google_mail(self, parsed, *, method):
        if not self.require_application_session():
            return
        try:
            service = self.google_mail_service()
            route = parsed.path.removeprefix("/api/google/mail/").split("/")
            if method == "GET":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, max_num_fields=8)
                if any(len(values) != 1 for values in query.values()):
                    raise google_mail.failure()
                query = {key: values[0] for key, values in query.items()}
                google_mail.fields(query, ("companyID", "grantID"), ("folder", "query", "pageToken", "maxResults"))
                context = service.context(self._application_session_id, query.pop("companyID"), query.pop("grantID"))
                if route == ["hood-review"] and not query and not parsed.params:
                    result = hood_review.reviewer(context)
                elif route == ["messages"]:
                    result = service.page(context, folder=query.pop("folder", "Inbox"), query=query.pop("query", ""),
                        page_token=query.pop("pageToken", None), maximum=int(query.pop("maxResults", "25")))
                elif route == ["outbox"]:
                    google_mail.fields(query, (), ("pageToken",))
                    result = service.outbox(context, before=query.get("pageToken"))
                elif not query and len(route) == 2 and route[0] == "messages":
                    result = service.message(context, route[1])
                elif not query and len(route) == 4 and route[0] == "messages" and route[2] == "attachments":
                    result = service.attachment(context, route[1], route[3])
                elif not query and len(route) == 2 and route[0] == "operations":
                    result = service.outcome(context, route[1])
                elif not query and len(route) == 3 and route[0] == "operations" and route[2] == "message":
                    result = service.saved_message(context, route[1])
                elif not query and len(route) == 3 and route[0] == "operations" and route[2] == "recovery":
                    original = service.original(context, route[1])
                    result = (service.recover_send if original["kind"] == "send" else service.recover_action)(context, route[1])
                else:
                    raise google_mail.failure()
            elif method == "POST" and route == ["hood-review"] and not parsed.query and not parsed.params:
                lengths = self.headers.get_all("Content-Length", [])
                if (len(lengths) != 1 or not re.fullmatch(r"[0-9]+", lengths[0])
                        or self.headers.get("Transfer-Encoding") is not None):
                    raise google_mail.failure()
                payload = google_connections.strict_json(self.read_limited_body(8192))
                result = hood_review.submit(service, self._application_session_id, payload,
                    storage_root=STORAGE_ROOT, slots=DOCUMENT_DOWNLOAD_SLOTS, maximum=MAX_DOCUMENT_BYTES)
            elif method == "POST" and not parsed.query:
                maximum = google_mail.MAX_MESSAGE_BYTES if route == ["outbox"] else 8192
                payload = google_connections.strict_json(self.read_limited_body(maximum))
                google_mail.fields(payload, ("companyID", "grantID"), ("id", "message", "threadID", "action"))
                context = service.context(self._application_session_id, payload.pop("companyID"), payload.pop("grantID"))
                if route == ["outbox"]:
                    google_mail.fields(payload, ("id", "message"))
                    result = service.prepare_send(context, payload["id"], payload["message"])
                elif len(route) == 3 and route[0] == "messages" and route[2] == "actions":
                    google_mail.fields(payload, ("id", "threadID", "action"))
                    result = service.action(context, payload["id"], message=route[1], thread=payload["threadID"], action=payload["action"])
                elif len(route) == 3 and route[0] == "operations" and route[2] in {"send", "cancel"} and not payload:
                    result = (service.send if route[2] == "send" else service.cancel)(context, route[1])
                else:
                    raise google_mail.failure()
            else:
                raise google_mail.failure()
            self.write_json(result)
        except google_connections.ConnectionError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError, KeyError, AttributeError, RecursionError):
            self.write_json({"error": "The original mail request could not be verified.", "code": "invalid_mail"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Shared mail storage is unavailable. Keep the original request for recovery.", "code": "storage_unavailable"}, status=503)

    def handle_google_connection(self, parsed, *, method):
        if not self.require_application_session():
            return
        service, session_id = self.google_connection_service(), self._application_session_id
        try:
            if method == "GET" and parsed.path == "/api/google/connection":
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, max_num_fields=2)
                if set(query) != {"companyID"} or len(query["companyID"]) != 1:
                    raise google_connections.invalid()
                result = service.status(session_id, query["companyID"][0])
            elif method == "GET" and not parsed.query:
                result = service.attempt_status(session_id, parsed.path.removeprefix("/api/google/authorizations/"))
            elif method == "POST" and not parsed.query:
                payload = google_connections.strict_json(self.read_limited_body(4096).decode("utf-8"))
                if parsed.path == "/api/google/authorizations":
                    result = service.start(session_id, payload)
                elif parsed.path == "/api/google/connection/disconnect" and isinstance(payload, dict) and set(payload) == {"companyID", "grantID"}:
                    result = service.disconnect(session_id, payload["companyID"], payload["grantID"])
                elif parsed.path.startswith("/api/google/authorizations/") and parsed.path.endswith("/cancel") and isinstance(payload, dict):
                    result = service.cancel(session_id, parsed.path.removeprefix("/api/google/authorizations/").removesuffix("/cancel"),
                        None if payload == {} else payload)
                else:
                    raise google_connections.invalid()
            else:
                raise google_connections.invalid()
            self.write_json(result)
        except google_connections.ConnectionError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, TypeError, UnicodeDecodeError):
            self.write_json({"error": "Invalid Google connection request", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Google connection storage is unavailable", "code": "storage_unavailable"}, status=503)

    def handle_google_callback(self, parsed):
        # The state binds this public callback to the initiating approved session.
        # No provider errors, tokens, scope strings, emails or codes are rendered.
        redirect = None
        try:
            result = self.google_connection_service().callback(parsed.query)
            message = "Google connection saved. Close this tab and return to GunnAire Ops." if result["state"] == "connected" else "Google connection was not approved. Return to GunnAire Ops to continue."
            # Fixed native handoff contains only the original request ID. The
            # app must recover its authenticated server outcome, not trust URL data.
            redirect = "gunnaireops://oauth/google/connection?attemptID=" + google_connections.identifier(result["id"])
            status = 303
        except google_connections.ConnectionError as error:
            message, status = "Google connection could not be completed. Return to GunnAire Ops to check the original request.", error.status
        except Exception:
            message, status = "Google connection could not be confirmed. Return to GunnAire Ops to check the original request.", 503
        data = ("<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>GunnAire Ops Google connection</title><main><h1>Google connection</h1><p>" + message + "</p></main></html>").encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if redirect:
            self.send_header("Location", redirect)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(data)

    def handle_customer_publication(self, parsed, *, method):
        if not self.require_application_session():
            return
        publisher = customer_publications.CustomerPublisher(
            db, CustomerQBOProvider, encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        session_id = self._application_session_id
        suffix = parsed.path.removeprefix("/api/customer-publications")
        parts = suffix.strip("/").split("/") if suffix else []
        try:
            if method == "GET" and not parts:
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                if set(query) != {"companyID", "localCustomerID"} or any(len(value) != 1 for value in query.values()):
                    raise customer_publications.failure("invalid_query", "Choose one business customer.", 400)
                result = {"publications": publisher.list_for_customer(session_id, query["companyID"][0], query["localCustomerID"][0])}
            elif method == "POST" and not parsed.query:
                payload = json.loads(self.read_limited_body(32768).decode("utf-8"))
                if not parts:
                    result = publisher.publish(session_id, payload)
                elif parts == ["update"]:
                    result = publisher.update(session_id, payload)
                elif len(parts) == 2 and isinstance(payload, dict) and not payload:
                    identifier, action = parts
                    if action == "recover":
                        result = publisher.run(session_id, identifier)
                    elif action == "cancel":
                        result = publisher.cancel(session_id, identifier)
                    else:
                        raise customer_publications.failure("invalid_action", "Choose recover or cancel for this customer attempt.", 400)
                else:
                    raise customer_publications.failure("invalid_request", "Use the supported customer publication fields only.", 400)
            else:
                raise customer_publications.failure("not_found", "Customer publication action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid customer publication request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Customer publication storage is unavailable. Keep the original attempt for review.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)

    def handle_time_publication(self, parsed, *, method):
        if not self.require_application_session():
            return
        publisher = time_publications.TimePublisher(
            db, lambda context, authorize: TimeQBOProvider(context, authorize, qbo_authorized_bearer),
            lambda context, authorize: TimeWorkerQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        try:
            root = "/api/time-publications"
            session = self._application_session_id
            action = re.fullmatch(re.escape(root) + r"/([0-9a-f-]{36})/(confirm|recover|cancel|adopt)", parsed.path)
            if method == "GET" and parsed.path == root:
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True, max_num_fields=2)
                if any(len(value) != 1 for value in query.values()):
                    raise time_publications.failure("invalid_query", "Choose one original time entry.", 400)
                result = publisher.list_for_entry(session, {key: value[0] for key, value in query.items()})
            elif method == "POST" and not parsed.query and (parsed.path == root or action):
                payload = qbo_change_capture.strict_json(self.read_limited_body(32768).decode("utf-8"))
                if parsed.path == root:
                    result = publisher.prepare(session, payload)
                else:
                    identifier, name = action.groups()
                    if name == "recover":
                        if payload != {}:
                            raise time_publications.failure("invalid_request", "Recover the original time without replacement values.", 400)
                        result = publisher.recover(session, identifier)
                    elif name == "cancel":
                        result = publisher.cancel(session, identifier, payload)
                    else:
                        result = publisher.decision(session, identifier, payload, adoption=name == "adopt")
            else:
                raise time_publications.failure("not_found", "Time publication action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid time publication request", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Time publication storage is unavailable. Keep the original proposal.", "code": "storage_unavailable"}, status=503)

    def handle_time_worker_mapping(self, parsed, *, method):
        if not self.require_application_session():
            return
        service = time_worker_mappings.TimeWorkerMappings(
            db, lambda context, authorize: TimeWorkerQBOProvider(context, authorize, qbo_authorized_bearer),
            encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        try:
            if method == "GET" and parsed.path in ("/api/time-worker-mappings", "/api/time-worker-mappings/candidate"):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True, max_num_fields=4)
                if any(len(value) != 1 for value in query.values()):
                    raise time_worker_mappings.failure("invalid_query", "Choose one original worker mapping.", 400)
                result = service.context(self._application_session_id, {key: value[0] for key, value in query.items()},
                                         candidate=parsed.path.endswith("/candidate"))
            elif method == "POST" and parsed.path == "/api/time-worker-mappings" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(8192).decode("utf-8"))
                result = service.save(self._application_session_id, payload)
            else:
                raise time_worker_mappings.failure("not_found", "Worker mapping action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid worker mapping request", "code": "invalid_request"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Worker mapping storage is unavailable. Keep the original review.", "code": "storage_unavailable"}, status=503)

    def handle_catalog_publication(self, parsed, *, method):
        if not self.require_application_session():
            return
        publisher = catalog_publications.CatalogPublisher(
            db, CatalogQBOProvider, encrypt_catalog_payload, decrypt_catalog_payload, record_audit_event,
        )
        session_id = self._application_session_id
        suffix = parsed.path.removeprefix("/api/catalog-publications")
        parts = suffix[1:].split("/") if suffix.startswith("/") else []
        try:
            if method == "GET" and (not suffix or suffix == "/context"):
                query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, strict_parsing=True, max_num_fields=2)
                if set(query) != {"companyID", "localItemID"} or any(len(value) != 1 for value in query.values()):
                    raise payment_attempts.AttemptError("invalid_query", "Choose one business catalog item.", 400)
                result = (publisher.context(session_id, {key: value[0] for key, value in query.items()}) if suffix == "/context" else
                          {"publications": publisher.list_for_item(session_id, query["companyID"][0], query["localItemID"][0])})
            elif method == "POST" and not parsed.query:
                payload = qbo_change_capture.strict_json(self.read_limited_body(32768).decode("utf-8"))
                if not suffix:
                    result = publisher.publish(session_id, payload)
                elif len(parts) == 2 and isinstance(payload, dict) and not payload:
                    identifier, action = parts
                    if action == "recover":
                        result = publisher.run(session_id, identifier)
                    elif action == "cancel":
                        result = publisher.cancel(session_id, identifier)
                    else:
                        raise payment_attempts.AttemptError("invalid_action", "Choose recover or cancel for this catalog attempt.", 400)
                else:
                    raise payment_attempts.AttemptError("invalid_request", "Use the supported catalog publication fields only.", 400)
            else:
                raise payment_attempts.AttemptError("not_found", "Catalog action not found.", 404)
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError, TypeError):
            self.write_json({"error": "Invalid catalog publication request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Catalog publication storage is unavailable. Review the original attempt before retrying.",
                             "code": "storage_unavailable"}, status=HTTPStatus.SERVICE_UNAVAILABLE)


    def handle_field_payment_review(self, parsed):
        if not self.require_application_session():
            return
        try:
            query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True, max_num_fields=10)
            if any(len(value) != 1 for value in query.values()):
                raise ValueError()
            service = field_payment_review.FieldPaymentReview(db, read_payment_provider_record, record_audit_event)
            action = service.context if parsed.path.endswith("/context") else service.review
            result = action(self._application_session_id, {key: value[0] for key, value in query.items()})
            self.write_json(result)
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError):
            self.write_json({"error": "Choose one original business invoice.", "code": "invalid_query"}, status=400)
        except (sqlite3.Error, RuntimeError):
            self.write_json({"error": "Payment review is unavailable. No payment was sent.", "code": "review_unavailable"}, status=503)

    def handle_payment_attempt(self, parsed, *, method):
        if not self.require_application_session():
            return
        session_id = self._application_session_id
        journal = payment_attempts.PaymentAttemptJournal(
            db,
            lambda context, invoice_id: read_payment_provider_record(context, "invoice", invoice_id),
            lambda context, kind, rail, source, provider_id: read_payment_provider_record(
                context, "transaction", provider_id, kind=kind, rail=rail, source_id=source,
            ),
            lambda context, kind, accounting_id: read_payment_provider_record(context, "accounting", accounting_id, kind=kind),
            record_audit_event,
            decrypt=decrypt_catalog_payload,
        )
        suffix = parsed.path.removeprefix("/api/payment-attempts")
        parts = suffix.strip("/").split("/") if suffix else []
        try:
            if method == "GET":
                if not parts:
                    query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    if set(query) != {"companyID", "invoiceID"} or any(len(value) != 1 for value in query.values()):
                        raise payment_attempts.AttemptError("invalid_query", "Choose one company invoice to review.", 400)
                    result = journal.list_for_invoice(session_id, query["companyID"][0], query["invoiceID"][0])
                    self.write_json({"attempts": result})
                    return
                if len(parts) == 1:
                    result = journal.get(session_id, parts[0])
                else:
                    raise payment_attempts.AttemptError("not_found", "Payment action not found.", 404)
            else:
                payload = json.loads(self.read_limited_body(8192).decode("utf-8"))
                if not isinstance(payload, dict):
                    raise payment_attempts.AttemptError("invalid_request", "A payment request object is required.", 400)
                if not parts:
                    result = journal.reserve(session_id, payload)
                elif len(parts) == 2:
                    attempt_id, action = parts
                    if action in ("begin", "cancel", "unknown") and not payload:
                        result = getattr(journal, action)(session_id, attempt_id)
                    elif action == "confirm" and set(payload) == {"providerID"}:
                        result = journal.confirm(session_id, attempt_id, payload["providerID"])
                    elif action == "complete" and set(payload) == {"accountingID"}:
                        result = journal.complete(session_id, attempt_id, payload["accountingID"])
                    else:
                        raise payment_attempts.AttemptError("invalid_action", "Use the supported payment action fields only.", 400)
                else:
                    raise payment_attempts.AttemptError("not_found", "Payment action not found.", 404)
            self.write_json({"attempt": result})
        except payment_attempts.AttemptError as error:
            self.write_json({"error": str(error), "code": error.code}, status=error.status)
        except (ValueError, UnicodeDecodeError):
            self.write_json({"error": "Invalid payment attempt request", "code": "invalid_request"}, status=HTTPStatus.BAD_REQUEST)
        except (sqlite3.Error, RuntimeError):
            self.write_json(
                {"error": "Payment verification storage is unavailable; review existing attempts before retrying", "code": "storage_unavailable"},
                status=HTTPStatus.SERVICE_UNAVAILABLE,
            )

    def store_payment_collection(self) -> None:
        try:
            payload = self.read_json()
        except json.JSONDecodeError:
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return

        payment_id = str(payload.get("paymentID") or "").strip()
        customer_name = str(payload.get("customerName") or "").strip()
        method = str(payload.get("method") or "").strip().lower()
        collected_at = str(payload.get("collectedAt") or "").strip() or utc_now()
        try:
            amount = float(payload.get("amount"))
        except (TypeError, ValueError):
            self.write_json({"error": "Payment amount must be numeric"}, status=HTTPStatus.BAD_REQUEST)
            return

        if not payment_id:
            self.write_json({"error": "Missing paymentID"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not customer_name:
            self.write_json({"error": "Missing customerName"}, status=HTTPStatus.BAD_REQUEST)
            return
        if amount <= 0:
            self.write_json({"error": "Payment amount must be greater than zero"}, status=HTTPStatus.BAD_REQUEST)
            return
        if method not in {"card", "ach", "cash", "check"}:
            self.write_json({"error": "Payment method must be card, ach, cash, or check"}, status=HTTPStatus.BAD_REQUEST)
            return

        record_id = str(uuid.uuid4())
        created_at = utc_now()
        invoice_id = payload.get("invoiceID") if isinstance(payload.get("invoiceID"), str) else None
        invoice_quickbooks_id = payload.get("invoiceQuickBooksID") if isinstance(payload.get("invoiceQuickBooksID"), str) else None
        customer_email = payload.get("customerEmail") if isinstance(payload.get("customerEmail"), str) else None
        card_last4 = payload.get("cardLast4") if isinstance(payload.get("cardLast4"), str) else None
        authorization_reference = payload.get("authorizationReference") if isinstance(payload.get("authorizationReference"), str) else None
        processor = payload.get("processor") if isinstance(payload.get("processor"), str) else None
        notes = payload.get("notes") if isinstance(payload.get("notes"), str) else None
        principal = self.principal() or {}
        collected_by = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        collector_role = principal.get("role")
        if not collected_by:
            self.write_json({"error": "Authenticated collector identity is required"}, status=HTTPStatus.UNAUTHORIZED)
            return
        assignment_changes: list[tuple[str, str]] = []
        with db() as connection:
            existing = connection.execute(
                "SELECT * FROM payment_collections WHERE payment_id = ?",
                (payment_id,),
            ).fetchone()
            if existing is not None:
                same_payment = (
                    existing["invoice_id"] == invoice_id
                    and existing["invoice_quickbooks_id"] == invoice_quickbooks_id
                    and existing["customer_name"] == customer_name
                    and abs(float(existing["amount"]) - amount) <= 0.0001
                    and existing["method"] == method
                    and existing["authorization_reference"] == authorization_reference
                )
                if not same_payment:
                    self.write_json(
                        {"error": "Payment ID already exists with different accounting details"},
                        status=HTTPStatus.CONFLICT,
                    )
                    return
                assignment_changes = reconcile_field_payment_assignments(
                    connection,
                    invoice_id=invoice_id,
                    actor_email=collected_by,
                    actor_role=collector_role,
                    payment_id=payment_id,
                    occurred_at=collected_at,
                )
                self.write_json(
                    {
                        "id": existing["id"],
                        "paymentID": existing["payment_id"],
                        "createdAt": existing["created_at"],
                        "idempotentReplay": True,
                        "assignmentUpdates": [
                            {"id": assignment_id, "status": status}
                            for assignment_id, status in assignment_changes
                        ],
                    },
                    status=HTTPStatus.OK,
                )
                return
            connection.execute(
                """
                INSERT INTO payment_collections(
                    id, payment_id, invoice_id, invoice_quickbooks_id, customer_name,
                    customer_email, amount, method, card_last4, authorization_reference,
                    processor, notes, collected_by, collected_at, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    record_id,
                    payment_id,
                    invoice_id,
                    invoice_quickbooks_id,
                    customer_name,
                    customer_email,
                    amount,
                    method,
                    card_last4,
                    authorization_reference,
                    processor,
                    notes,
                    collected_by,
                    collected_at,
                    created_at,
                ),
            )
            row = connection.execute(
                "SELECT id, payment_id, created_at FROM payment_collections WHERE payment_id = ?",
                (payment_id,),
            ).fetchone()
            assignment_changes = reconcile_field_payment_assignments(
                connection,
                invoice_id=invoice_id,
                actor_email=collected_by,
                actor_role=collector_role,
                payment_id=payment_id,
                occurred_at=collected_at,
            )

        record_audit_event(collected_by, "upsert", "payment", payment_id)
        for assignment_id, status in assignment_changes:
            record_audit_event(collected_by, status, "field-payment", assignment_id)

        self.write_json(
            {
                "id": row["id"],
                "paymentID": row["payment_id"],
                "createdAt": row["created_at"],
                "assignmentUpdates": [
                    {"id": assignment_id, "status": status}
                    for assignment_id, status in assignment_changes
                ],
            },
            status=HTTPStatus.CREATED,
        )

    def store_customer_communication(self) -> None:
        try:
            payload = self.read_json()
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self.write_json({"error": "Invalid JSON"}, status=HTTPStatus.BAD_REQUEST)
            return

        record_id = str(payload.get("id") or "").strip()
        customer_name = str(payload.get("customerName") or "").strip()
        customer_email = normalize_email(payload.get("customerEmail") if isinstance(payload.get("customerEmail"), str) else None)
        subject = str(payload.get("subject") or "").strip()
        channel = str(payload.get("channel") or "email").strip().lower()
        raw_recipient = payload.get("recipient") if isinstance(payload.get("recipient"), str) else None
        if channel == "email":
            recipient = normalize_email(raw_recipient)
        elif channel == "text":
            recipient = normalize_text_recipient(raw_recipient)
        else:
            recipient = (raw_recipient or "").strip()
        direction = str(payload.get("direction") or "outbound").strip().lower()
        delivery_status = str(payload.get("deliveryStatus") or "").strip().lower()
        workflow = str(payload.get("workflow") or "general").strip()
        template_version = str(payload.get("templateVersion") or f"{workflow}-v1").strip()
        provider_status_detail = str(payload.get("providerStatusDetail") or "").replace("\r", " ").replace("\n", " ").strip()
        provider_message_id = str(payload.get("providerMessageID") or "").strip() or None
        attachment_names = payload.get("attachmentFileNames")
        if (
            not isinstance(attachment_names, list)
            or len(attachment_names) > 50
            or not all(isinstance(value, str) and 1 <= len(value.strip()) <= 255 for value in attachment_names)
        ):
            self.write_json({"error": "attachmentFileNames must be a string array"}, status=HTTPStatus.BAD_REQUEST)
            return
        try:
            uuid.UUID(record_id)
        except (ValueError, AttributeError):
            self.write_json({"error": "Invalid communication identifier"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not customer_name or len(customer_name) > 200 or not recipient or not subject or len(subject) > 500:
            self.write_json({"error": "Missing communication identity, customer, recipient, or subject"}, status=HTTPStatus.BAD_REQUEST)
            return
        if channel not in {"email", "text"} or direction != "outbound" or delivery_status not in {"sent", "failed", "suppressed"}:
            self.write_json({"error": "Unsupported communication state"}, status=HTTPStatus.BAD_REQUEST)
            return
        if workflow not in SUPPORTED_COMMUNICATION_WORKFLOWS:
            self.write_json({"error": "Unsupported communication workflow"}, status=HTTPStatus.BAD_REQUEST)
            return
        if not re.fullmatch(r"[A-Za-z0-9._-]{1,80}", template_version):
            self.write_json({"error": "Invalid communication template version"}, status=HTTPStatus.BAD_REQUEST)
            return
        if len(provider_status_detail) > 400 or (provider_message_id is not None and len(provider_message_id) > 200):
            self.write_json({"error": "Communication provider metadata is too long"}, status=HTTPStatus.BAD_REQUEST)
            return

        relationship_values: dict[str, str | None] = {}
        for payload_key, storage_key in (
            ("serviceCallID", "service_call_id"),
            ("invoiceID", "invoice_id"),
            ("estimateID", "estimate_id"),
            ("maintenanceContractID", "maintenance_contract_id"),
        ):
            raw_value = str(payload.get(payload_key) or "").strip()
            if not raw_value:
                relationship_values[storage_key] = None
                continue
            try:
                relationship_values[storage_key] = str(uuid.UUID(raw_value))
            except ValueError:
                self.write_json({"error": f"Invalid {payload_key}"}, status=HTTPStatus.BAD_REQUEST)
                return

        consent_snapshot = payload.get("consentSnapshot")
        if consent_snapshot is not None:
            if (
                not isinstance(consent_snapshot, dict)
                or not isinstance(consent_snapshot.get("allowsTransactionalEmail"), bool)
                or not isinstance(consent_snapshot.get("allowsServiceText"), bool)
                or not isinstance(consent_snapshot.get("allowsMarketing"), bool)
                or consent_snapshot.get("preferredContactMethod") not in {"email", "text", "phone"}
                or (
                    consent_snapshot.get("consentUpdatedAt") is not None
                    and not isinstance(consent_snapshot.get("consentUpdatedAt"), str)
                )
            ):
                self.write_json({"error": "Invalid communication consent snapshot"}, status=HTTPStatus.BAD_REQUEST)
                return
        consent_snapshot_json = json.dumps(consent_snapshot, separators=(",", ":"), sort_keys=True) if consent_snapshot else None

        def normalized_timestamp(value: object, *, fallback: str | None = None) -> str | None:
            raw_value = str(value or "").strip()
            if not raw_value:
                return fallback
            parsed = datetime.fromisoformat(raw_value.replace("Z", "+00:00"))
            if parsed.tzinfo is None:
                raise ValueError("Timestamp must include a timezone")
            return parsed.astimezone(timezone.utc).isoformat()

        try:
            occurred_at = normalized_timestamp(payload.get("occurredAt"), fallback=utc_now())
            delivered_at = normalized_timestamp(
                payload.get("deliveredAt"),
                fallback=occurred_at if delivery_status == "sent" else None,
            )
        except ValueError:
            self.write_json({"error": "Invalid communication timestamp"}, status=HTTPStatus.BAD_REQUEST)
            return
        if delivery_status != "sent":
            delivered_at = None

        principal = self.principal() or {}
        actor_email = normalize_email(principal.get("email") if isinstance(principal.get("email"), str) else None)
        created_at = utc_now()
        with db() as connection:
            existing = connection.execute(
                "SELECT * FROM customer_communications WHERE id = ?", (record_id,)
            ).fetchone()
            if existing is not None:
                same_operation = (
                    existing["customer_name"] == customer_name
                    and existing["channel"] == channel
                    and existing["direction"] == direction
                    and existing["recipient"] == recipient
                    and existing["subject"] == subject
                    and existing["delivery_status"] == delivery_status
                    and existing["workflow"] == workflow
                    and existing["template_version"] == template_version
                )
                if not same_operation:
                    self.write_json(
                        {"error": "Communication identifier already belongs to a different immutable attempt"},
                        status=HTTPStatus.CONFLICT,
                    )
                    return
                connection.execute(
                    """
                    UPDATE customer_communications
                    SET maintenance_contract_id = COALESCE(maintenance_contract_id, ?),
                        workflow = CASE WHEN workflow = 'general' THEN ? ELSE workflow END,
                        template_version = CASE WHEN template_version = 'general-v1' THEN ? ELSE template_version END,
                        actor_email = COALESCE(actor_email, ?),
                        consent_snapshot_json = COALESCE(consent_snapshot_json, ?),
                        provider_status_detail = COALESCE(provider_status_detail, ?),
                        delivered_at = COALESCE(delivered_at, ?),
                        provider_message_id = COALESCE(provider_message_id, ?)
                    WHERE id = ?
                    """,
                    (
                        relationship_values["maintenance_contract_id"], workflow, template_version,
                        actor_email, consent_snapshot_json, provider_status_detail or None,
                        delivered_at, provider_message_id, record_id,
                    ),
                )
                row = connection.execute("SELECT * FROM customer_communications WHERE id = ?", (record_id,)).fetchone()
                self.write_json(communication_record(row), status=HTTPStatus.OK)
                return
            connection.execute(
                """
                INSERT INTO customer_communications(
                    id, customer_name, customer_email, service_call_id, invoice_id, estimate_id,
                    maintenance_contract_id, channel, direction, recipient, subject, delivery_status,
                    workflow, template_version, actor_email, consent_snapshot_json,
                    provider_status_detail, delivered_at, attachment_file_names_json,
                    provider_message_id, occurred_at, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    record_id, customer_name, customer_email,
                    relationship_values["service_call_id"], relationship_values["invoice_id"],
                    relationship_values["estimate_id"], relationship_values["maintenance_contract_id"],
                    channel, direction, recipient, subject, delivery_status, workflow,
                    template_version, actor_email, consent_snapshot_json, provider_status_detail or None,
                    delivered_at, json.dumps([value.strip() for value in attachment_names]),
                    provider_message_id, occurred_at, created_at,
                ),
            )
            row = connection.execute("SELECT * FROM customer_communications WHERE id = ?", (record_id,)).fetchone()
        record_audit_event(actor_email, "create", "customer-communication", record_id)
        self.write_json(communication_record(row), status=HTTPStatus.CREATED)

    @contextmanager
    def document_download_capacity(self):
        # Keep verified bytes admitted until the socket write finishes or fails.
        # Streaming before proof/revocation checks would expose unverified bytes.
        slots = DOCUMENT_DOWNLOAD_SLOTS
        if not slots.acquire(blocking=False):
            self.write_json({"error": "Document download capacity is busy; retry later"},
                            status=HTTPStatus.SERVICE_UNAVAILABLE)
            yield False
            return
        try:
            yield True
        finally:
            slots.release()

    def write_media_bytes(self, data: bytes, content_type: str, filename: str) -> None:
        safe_name = safe_filename(filename)
        self.send_response(HTTPStatus.OK)
        self.send_cors_headers()
        self.send_header("Content-Type", content_type if document_storage.content_type(content_type) else "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Disposition", f'attachment; filename="{safe_name}"')
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(data)

    def download_document(self, document_id: str, *, manifest_only=False) -> None:
        if not document_id:
            self.write_json({"error": "Missing document id"}, status=HTTPStatus.BAD_REQUEST)
            return
        with db() as connection:
            row = connection.execute(
                "SELECT * FROM documents WHERE id = ?",
                (document_id,),
            ).fetchone()
        if row is None:
            self.write_json({"error": "Document not found"}, status=HTTPStatus.NOT_FOUND)
            return
        if document_contains_financial_data(row) and not self.has_billing_document_access():
            self.write_json({"error": "Financial access required"}, status=HTTPStatus.FORBIDDEN)
            return

        if manifest_only:
            try:
                self.write_json(document_storage.content_proof(row))
            except document_storage.DocumentReadError as error:
                self.write_json({"error": str(error)}, status=error.status)
            return
        with self.document_download_capacity() as admitted:
            if not admitted:
                return
            principal = self.principal()
            try:
                proof = document_storage.content_proof(row)
                data = document_storage.read_document(STORAGE_ROOT, row["stored_path"],
                    expected_bytes=proof["fileSizeBytes"], expected_sha256=proof["fileSHA256"])
            except document_storage.DocumentReadError as error:
                self.write_json({"error": str(error)}, status=error.status)
                return
            # The first principal is request-cached. A slow disk read must not
            # outlive logout, revocation, role change, or a changed document binding.
            self._principal = None
            self._principal_checked = False
            current_principal = self.principal()
            if current_principal is None or current_principal != principal:
                self.write_json({"error": "Document access changed during download"}, status=HTTPStatus.FORBIDDEN)
                return
            with db() as connection:
                current = connection.execute("SELECT * FROM documents WHERE id=?", (document_id,)).fetchone()
            if current is None or dict(current) != dict(row):
                self.write_json({"error": "Document binding changed during download"}, status=HTTPStatus.CONFLICT)
                return
            self.write_media_bytes(data, row["content_type"], row["filename"])

    def write_json(self, payload: dict[str, object], status: HTTPStatus = HTTPStatus.OK, require_auth: bool = True) -> None:
        data = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_cors_headers()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(data)

    def send_cors_headers(self) -> None:
        origin = self.headers.get("Origin", "").strip().rstrip("/")
        if origin and origin in ALLOWED_CORS_ORIGINS:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type, Idempotency-Key, X-GunnAire-Google-ID-Token")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")

    def log_message(self, format: str, *args: object) -> None:
        timestamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        message = redact_capability_tokens(format % args)
        # Search terms and provider resource IDs can identify customer mail.
        message = re.sub(r"/api/google/mail/[^\s\"]*", "/api/google/mail/[redacted]", message)
        message = re.sub(r"/api/google/drive/billing-pdf-intents(?:[^\s\"]*)?",
                         "/api/google/drive/billing-pdf-intents/[redacted]", message)
        message = re.sub(r"/api/qbo/change-capture(?:\?[^\s\"]*)?", "/api/qbo/change-capture", message)
        message = re.sub(r"/api/qbo-document-uploads(?:[/?][^\s\"]*)?", "/api/qbo-document-uploads/[redacted]", message)
        message = re.sub(r"/api/document-uploads(?:[/?][^\s\"]*)?", "/api/document-uploads/[redacted]", message)
        message = re.sub(r"/api/field-payment-review(?:/context)?(?:\?[^\s\"]*)?", "/api/field-payment-review", message)
        message = re.sub(r"/api/time-worker-mappings(?:[/?][^\s\"]*)?", "/api/time-worker-mappings/[redacted]", message)
        message = re.sub(r"/api/workspace/staff-shares(?:[/?][^\s\"]*)?", "/api/workspace/staff-shares/[redacted]", message)
        message = re.sub(r"/api/workspace/replica-records(?:[/?][^\s\"]*)?", "/api/workspace/replica-records/[redacted]", message)
        message = re.sub(r"/api/workspace/full-records(?:[/?][^\s\"]*)?", "/api/workspace/full-records/[redacted]", message)
        message = re.sub(r"/api/workspace/field-edits(?:[/?][^\s\"]*)?", "/api/workspace/field-edits/[redacted]", message)
        message = re.sub(r"/api/workspace/invoice-line-requests(?:[/?][^\s\"]*)?", "/api/workspace/invoice-line-requests/[redacted]", message)
        message = re.sub(r"/api/workspace/invoice-applications(?:[/?][^\s\"]*)?", "/api/workspace/invoice-applications/[redacted]", message)
        message = re.sub(r"/api/time-publications(?:[/?][^\s\"]*)?", "/api/time-publications/[redacted]", message)
        print(f"{timestamp} {self.address_string()} {message}")


def configure_live_logging() -> None:
    """Flush each request log line immediately.

    Request lines are printed to stdout, which Python block-buffers when it is
    a pipe (Render captures logs through one), so on the hosted service they
    surfaced only when the process exited at the next deploy. Line buffering
    makes the log usable for live diagnosis; PYTHONUNBUFFERED=1 in the service
    environment has the same effect and is kept as a belt-and-braces setting.
    """
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            try:
                reconfigure(line_buffering=True)
            except (OSError, ValueError):
                pass


def validate_storage_keyrings() -> None:
    """Reject malformed staged settings before schema writes or worker startup."""
    for domain, legacy, configuration in (
        ("qbo", QBO_TOKEN_ENCRYPTION_KEY, QBO_STORAGE_KEYRING),
        ("google", GOOGLE_TOKEN_ENCRYPTION_KEY, GOOGLE_STORAGE_KEYRING),
        ("push", PUSH_TOKEN_ENCRYPTION_KEY, PUSH_STORAGE_KEYRING),
    ):
        if configuration:
            try:
                storage_keyring.StorageKeyring(domain, legacy, configuration)
            except ValueError:
                raise SystemExit("Invalid staged storage keyring configuration") from None


def load_protected_storage_keyrings() -> None:
    global QBO_STORAGE_KEYRING, GOOGLE_STORAGE_KEYRING, PUSH_STORAGE_KEYRING
    path = os.environ.get('GUNNAIRE_STORAGE_KEYRING_FILE', '').strip()
    if not path:
        return
    # An explicit file is authoritative; reject ambiguous environment overrides.
    if any(os.environ.get(name, '').strip() for name in (
            'GUNNAIRE_QBO_STORAGE_KEYRING', 'GUNNAIRE_GOOGLE_STORAGE_KEYRING', 'GUNNAIRE_PUSH_STORAGE_KEYRING')):
        raise SystemExit('Conflicting storage keyring sources')
    try:
        settings = storage_keyring_file.load(path, {
            'qbo': QBO_TOKEN_ENCRYPTION_KEY, 'google': GOOGLE_TOKEN_ENCRYPTION_KEY,
            'push': PUSH_TOKEN_ENCRYPTION_KEY})
    except ValueError:
        raise SystemExit('Protected storage keyring file is invalid or unavailable') from None
    QBO_STORAGE_KEYRING, GOOGLE_STORAGE_KEYRING, PUSH_STORAGE_KEYRING = (
        settings['qbo'], settings['google'], settings['push'])


def initialize_runtime(*, start_estimates: bool = True) -> None:
    if AUTH_MODE == "api-token" and not API_TOKEN:
        raise SystemExit("Set GUNNAIRE_BACKEND_API_TOKEN before starting api-token mode.")
    configure_live_logging()
    load_protected_storage_keyrings()
    validate_storage_keyrings()
    document_upload_storage.Policy.from_environment()
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    with storage_rotation_gate().operation():
        initialize_database()
    STORAGE_ROOT.mkdir(parents=True, exist_ok=True)
    start_push_delivery_worker()
    if start_estimates:
        start_billing_estimate_worker()
    start_backup_worker()


def main() -> None:
    initialize_runtime()
    server = BoundedBusinessServer((HOST, PORT), GunnAireBackendHandler)
    print(f"GunnAire backend listening on http://{HOST}:{PORT}")
    print(f"Service version: {SERVICE_VERSION}")
    print(f"Database: {DB_PATH}")
    print(f"Storage: {STORAGE_ROOT}")
    server.serve_forever()


if __name__ == "__main__":
    main()
