"""Admin-approved delivery of one uploaded unsigned hood report for internal review."""
from __future__ import annotations

import hashlib
import hmac
import json
import os
import re

try:
    from . import document_storage, google_connections as google, google_mail as mail, maintenance
except ImportError:  # Direct launch from Backend.
    import document_storage
    import google_connections as google
    import google_mail as mail
    import maintenance


def _recipient():
    raw = os.environ.get("GUNNAIRE_HOOD_REVIEW_EMAIL", "")
    try:
        if not raw.isascii():
            raise mail.failure()
        return mail.address(raw)
    except google.ConnectionError:
        raise google.ConnectionError("hood_review_unavailable",
            "An administrator must configure one hood report reviewer on the server.", 503) from None


def _uuid(value):
    identifier = google.identifier(value)
    if value.lower() != identifier or identifier == "00000000-0000-0000-0000-000000000000":
        raise mail.failure()
    return identifier


def _changed():
    return google.ConnectionError("hood_review_changed",
        "The reviewer or uploaded report does not match the preview. Reopen the original report.", 409)


def reviewer(context):
    if context.role != "Admin":
        raise mail.failure("mail_access", 403)
    return context.wrap(recipient=_recipient())


def _upload(connection, operation):
    return connection.execute("SELECT * FROM documents WHERE upload_operation_id=?", (operation,)).fetchone()


class _ReviewContext(mail.MailContext):
    """Recheck identity and the approved upload at each outbox and provider boundary."""
    original = None

    def check(self, connection=None):
        if connection is None:
            with self.service.google.database() as opened:
                return self.check(opened)
        actor = super().check(connection)
        if actor["role"] != "Admin":
            raise mail.failure("mail_access", 403)
        if self.original is not None:
            row = _upload(connection, self.original["upload_operation_id"])
            if row is None or dict(row) != self.original or self.recipient != _recipient():
                raise _changed()
        return actor


def _verify_upload(context, operation, job, digest, maximum):
    with context.service.google.database() as connection:
        context.check(connection)
        row = _upload(connection, operation)
        if row is None:
            raise google.ConnectionError("hood_upload_missing", "Upload the original report before submitting it.", 404)
        if row["upload_actor_email"] != context.owner:
            raise mail.failure("mail_access", 403)
        if (row["kind"] != "customer_document" or row["content_type"] != "application/pdf"
                or row["filename"] not in (f"Hood-Test-{operation}.pdf", f"Hood-Test-{operation.upper()}.pdf")
                or row["service_call_id"] not in (job, job.upper())
                or any(row[k] is not None for k in ("invoice_id", "estimate_id", "maintenance_contract_id"))
                or document_storage.financial_document(row)):
            raise _changed()
        proof = document_storage.content_proof(row)
        if proof["fileSizeBytes"] > maximum or not hmac.compare_digest(proof["fileSHA256"], digest):
            raise _changed()
        # Reconstruct the original immutable upload receipt, including the
        # original spelling of the job UUID used by the iOS upload.
        original = {
            "filename": row["filename"], "contentType": row["content_type"], "kind": row["kind"],
            "serviceCallID": row["service_call_id"], "invoiceID": row["invoice_id"],
            "estimateID": row["estimate_id"], "maintenanceContractID": row["maintenance_contract_id"],
            "customerEquipmentID": row["customer_equipment_id"], "equipmentName": row["equipment_name"],
            "customerName": row["customer_name"], "fileSizeBytes": row["file_size_bytes"],
            "fileSHA256": row["file_sha256"],
        }
        fingerprint = hashlib.sha256(json.dumps(original, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        if not isinstance(row["upload_request_sha256"], str) or not hmac.compare_digest(fingerprint, row["upload_request_sha256"]):
            raise _changed()
        context.original = dict(row)
        return row


@maintenance.operational
def submit(service, session, payload, *, storage_root, slots, maximum):
    mail.fields(payload, ("companyID", "grantID", "operationID", "jobID", "sha256", "recipient"))
    context = _ReviewContext(service, session, payload["companyID"], payload["grantID"])
    context.recipient = _recipient()
    if payload["recipient"] != context.recipient:
        raise _changed()
    operation, job = _uuid(payload["operationID"]), _uuid(payload["jobID"])
    digest = payload["sha256"]
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise mail.failure()
    maximum = min(maximum, mail.MAX_FILE_BYTES)
    if not slots.acquire(blocking=False):
        raise google.ConnectionError("capacity_busy", "The document reader is busy. Retry this report.", 503)
    try:
        row = _verify_upload(context, operation, job, digest, maximum)
        data = document_storage.read_document(storage_root, row["stored_path"], expected_bytes=row["file_size_bytes"],
                                              expected_sha256=digest, maximum=maximum)
        if not re.match(rb"%PDF-(?:1\.[0-7]|2\.0)[\r\n]", data) or not data.rstrip().endswith(b"%%EOF"):
            raise _changed()
        binding = {"jobID": job, "documentID": row["id"], "sha256": digest}
        message = {
            "to": [context.recipient],
            "subject": "GunnAire hood performance test for review",
            "body": f"Please review the attached unsigned hood performance test for job {job} and reply with any corrections.",
            "attachments": [{"name": row["filename"], "mimeType": "application/pdf", "data": mail.encoded(data)}],
        }
        del data
        prepared = service.prepare_send(context, operation, message, hood_review=binding)
        del message
    except document_storage.DocumentReadError as error:
        raise google.ConnectionError("hood_upload_unverified",
            "The server could not verify the original report. Keep the reviewed PDF.", error.status) from None
    finally:
        slots.release()

    # Gmail may have accepted a previous request even if its response was lost.
    # Only a prepared operation can be claimed. Recovery never posts another copy.
    try:
        if prepared["state"] in ("dispatching", "accepted", "review"):
            return service.recover_send(context, operation)
        if prepared["state"] == "prepared":
            return service.send(context, operation, hood_review=binding)
        return prepared
    except OSError:
        raise mail.failure("mail_unconfirmed", 502) from None
