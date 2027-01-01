"""End-to-end loopback tests with synthetic app sessions, uploads and Gmail."""
import base64
import hashlib
import json
import os
from pathlib import Path
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
import uuid
from email import policy
from email.parser import BytesParser
from http.server import ThreadingHTTPServer
from unittest import mock

from Backend import google_mail as mail
from Backend import gunnaire_backend as backend
from Backend import test_google_mail as fixtures


ROUTE = "/api/google/mail/hood-review"
PDF = b"%PDF-1.3\n% synthetic unsigned report\n%%EOF\n"
REVIEWER = "reviewer@example.invalid"


class HoodReviewTests(unittest.TestCase):
    def setUp(self):
        self.mail = fixtures.GoogleMailTests()
        self.mail.setUp()
        self.addCleanup(self.mail.doCleanups)
        self.fixture = self.mail.fixture
        self.scope = {"companyID": self.fixture.company, "grantID": self.mail.grant}
        self.job = str(uuid.uuid4())
        self.enterContext(mock.patch.dict(os.environ, {"GUNNAIRE_HOOD_REVIEW_EMAIL": REVIEWER}))
        self.enterContext(mock.patch.object(backend.GunnAireBackendHandler, "google_mail_service",
                                           return_value=self.mail.service))
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), backend.GunnAireBackendHandler)
        self.addCleanup(self.server.server_close)
        worker = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        worker.start()
        self.addCleanup(worker.join, 5)
        self.addCleanup(self.server.shutdown)

    def request(self, path, body=None, role="Admin"):
        token = self.fixture.tokens.get(role, "invalid")
        req = urllib.request.Request(f"http://127.0.0.1:{self.server.server_port}" + path,
            headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"},
            data=None if body is None else json.dumps(body).encode())
        try:
            response = urllib.request.urlopen(req, timeout=5)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            self.assertEqual(response.headers["Cache-Control"], "no-store")
            return response.status, json.load(response)

    def upload(self, *, role="Admin", data=PDF, **changes):
        operation = str(uuid.uuid4())
        payload = {"filename": f"Hood-Test-{operation.upper()}.pdf", "operationID": operation,
            "kind": "customer_document", "contentType": "application/pdf", "serviceCallID": self.job.upper(),
            "customerName": "Synthetic customer", "dataBase64": base64.b64encode(data).decode(), **changes}
        status, result = self.request("/api/documents", payload, role)
        self.assertEqual(status, 201, result)
        return {**self.scope, "jobID": self.job, "operationID": operation,
                "sha256": hashlib.sha256(data).hexdigest(), "recipient": REVIEWER}

    def test_preview_and_explicit_submission_confirm_one_encrypted_exact_copy(self):
        with mock.patch("builtins.print") as log:
            self.assertEqual(self.request(ROUTE + "?" + urllib.parse.urlencode(self.scope)), (200,
                {**self.scope, "recipient": REVIEWER, "actorEmail": "admin@example.invalid"}))
            payload = self.upload()
            self.assertEqual(self.mail.calls, [])
            status, result = self.request(ROUTE, payload)
            self.assertEqual(status, 200, result)
            self.assertEqual((result["id"], result["kind"], result["state"], result["messageID"]),
                             (payload["operationID"], "send", "confirmed", "sent1"))
            self.assertEqual(self.request(ROUTE, payload), (status, result))
            self.assertNotIn(REVIEWER, str(log.call_args_list))
        self.assertEqual(self.mail.post_count(), 1)
        message = BytesParser(policy=policy.default).parsebytes(mail.decoded(
            self.mail.messages["sent1"]["raw"], mail.MAX_MESSAGE_BYTES))
        self.assertEqual(message.get_all("To"), [REVIEWER])
        self.assertIsNone(message.get("Cc"))
        self.assertIsNone(message.get("Bcc"))
        self.assertIn(self.job, message.get_body().get_content())
        self.assertEqual(message["Message-ID"], f"<gunnaire-{payload['operationID']}@gunnaire.com>")
        attachment, = message.iter_attachments()
        self.assertEqual(attachment.get_filename(), f"Hood-Test-{payload['operationID'].upper()}.pdf")
        self.assertEqual(attachment.get_payload(decode=True), PDF)
        self.assertEqual(attachment.get_content_type(), "application/pdf")
        with backend.db() as connection:
            stored, = connection.execute("SELECT * FROM google_mail_operations").fetchall()
            self.assertNotIn(REVIEWER, json.dumps(dict(stored)))
            self.assertNotIn("Hood-Test", json.dumps(dict(stored)))

    def test_unconfigured_or_invalid_single_recipient_never_dispatches(self):
        payload = self.upload()
        for value in ("", "invalid", "a@example.invalid,b@example.invalid", REVIEWER + "\nBcc: x@example.invalid"):
            with self.subTest(value=value), mock.patch.dict(os.environ, {"GUNNAIRE_HOOD_REVIEW_EMAIL": value}):
                for result in (self.request(ROUTE + "?" + urllib.parse.urlencode(self.scope)), self.request(ROUTE, payload)):
                    self.assertEqual((result[0], result[1]["code"]), (503, "hood_review_unavailable"))
        self.assertEqual(self.mail.calls, [])

    def test_admin_access_and_exact_scope_required_for_metadata_and_submission(self):
        payload = self.upload()
        with backend.db() as connection:
            connection.execute("UPDATE users SET role='Dispatcher' WHERE email='admin@example.invalid'")
        for role in ("Dispatcher", "Admin", "Field Technician", "Standard", "Accounting", "anonymous"):
            with self.subTest(role=role):
                for result in (self.request(ROUTE + "?" + urllib.parse.urlencode(self.scope), role=role),
                               self.request(ROUTE, payload, role=role)):
                    self.assertNotEqual(result[0], 200)
                    self.assertNotIn(REVIEWER, json.dumps(result))
        self.assertEqual(self.mail.calls, [])

    def test_missing_upload_wrong_job_actor_file_or_recipient_never_claims(self):
        payload = self.upload()
        self.assertEqual(self.request(ROUTE, self.upload(role="Field Technician"))[0], 403)
        self.assertEqual(self.request(ROUTE, {**payload, "operationID": str(uuid.uuid4())})[0], 404)
        for change in ({"jobID": str(uuid.uuid4())}, {"recipient": "foreign@example.invalid"},
                       {"sha256": "0" * 64}, {"sha256": payload["sha256"].upper()},
                       {"companyID": str(uuid.uuid4())}, {"grantID": str(uuid.uuid4())},
                       {"operationID": "invalid"}, {"to": [REVIEWER]}, {"invoiceID": str(uuid.uuid4())}):
            with self.subTest(field=next(iter(change))):
                self.assertNotEqual(self.request(ROUTE, {**payload, **change})[0], 200)
        for change in ({"filename": f"Hood-Test-{uuid.uuid4()}.pdf"}, {"filename": "Other.pdf"},
                       {"kind": "service_report"}, {"contentType": "application/octet-stream"},
                       {"invoiceID": str(uuid.uuid4())}, {"estimateID": str(uuid.uuid4())},
                       {"maintenanceContractID": str(uuid.uuid4())}, {"data": b"not a PDF"},
                       {"data": b"%PDF-1.3\ntruncated"}):
            with self.subTest(field=next(iter(change))):
                self.assertEqual(self.request(ROUTE, self.upload(**change))[0], 409)
        self.assertEqual(self.mail.calls, [])
        with backend.db() as connection:
            self.assertEqual(connection.execute("SELECT COUNT(*) FROM google_mail_operations").fetchone()[0], 0)

    def test_altered_metadata_or_changed_file_fails_and_releases_capacity(self):
        payload = self.upload()
        with backend.db() as connection:
            path = Path(connection.execute("SELECT stored_path FROM documents").fetchone()[0])
        path.write_bytes(PDF.replace(b"unsigned", b"modified"))
        self.assertEqual(self.request(ROUTE, payload)[0], 409)
        path.write_bytes(PDF)
        with backend.db() as connection:
            connection.execute("UPDATE documents SET customer_name='other'")
        self.assertEqual(self.request(ROUTE, payload)[0], 409)
        self.assertTrue(backend.DOCUMENT_DOWNLOAD_SLOTS.acquire(blocking=False))
        try:
            self.assertEqual(self.request(ROUTE, payload)[0], 503)
        finally:
            backend.DOCUMENT_DOWNLOAD_SLOTS.release()
        self.assertEqual(self.mail.calls, [])

    def test_revocation_during_read_prevents_provider_dispatch(self):
        payload = self.upload()
        original = backend.document_storage.read_document
        def revoke(*args, **kwargs):
            data = original(*args, **kwargs)
            with backend.db() as connection:
                connection.execute("UPDATE users SET role='Dispatcher' WHERE email='admin@example.invalid'")
            return data
        with mock.patch.object(backend.document_storage, "read_document", revoke):
            self.assertEqual(self.request(ROUTE, payload)[0], 403)
        self.assertEqual(self.mail.calls, [])

    def test_lost_reply_recovers_sent_evidence_without_duplicate_delivery(self):
        payload = self.upload()
        self.mail.after_post = mock.Mock(side_effect=TimeoutError())
        self.assertEqual(self.request(ROUTE, payload)[0], 502)
        status, result = self.request(ROUTE, payload)
        self.assertEqual((status, result["state"]), (200, "confirmed"))
        self.assertEqual(self.mail.post_count(), 1)

    def test_uncertain_send_without_provider_evidence_cannot_be_retried(self):
        payload = self.upload()
        def lost(method, *args):
            if method == "POST":
                raise mail.failure("mail_unconfirmed", 502)
        self.mail.on_request = lost
        self.assertEqual(self.request(ROUTE, payload)[0], 502)
        self.assertEqual(self.request(ROUTE, payload)[0], 409)
        self.assertEqual(self.mail.post_count(), 1)

    def test_foreign_generic_operation_never_counts_as_review(self):
        payload = self.upload()
        self.mail.service.prepare_send(self.mail.context(), payload["operationID"], self.mail.outgoing)
        self.assertEqual(self.request(ROUTE, payload)[0], 409)
        self.assertEqual(self.mail.calls, [])

    def test_prepared_review_requires_reconfirmation_on_dedicated_route(self):
        payload = self.upload()
        with mock.patch.object(self.mail.service, "send", side_effect=RuntimeError("synthetic interruption")):
            self.assertEqual(self.request(ROUTE, payload)[0], 503)
        route = "/api/google/mail/operations/" + payload["operationID"] + "/send"
        self.assertEqual(self.request(route, self.scope)[0], 403)
        with mock.patch.dict(os.environ, {"GUNNAIRE_HOOD_REVIEW_EMAIL": "changed@example.invalid"}):
            self.assertEqual(self.request(ROUTE, payload)[0], 409)
            self.assertEqual(self.request(ROUTE, {**payload, "recipient": "changed@example.invalid"})[0], 409)
        self.assertEqual(self.mail.calls, [])
        self.assertEqual(self.request(ROUTE, payload)[1]["state"], "confirmed")
        self.assertEqual(self.mail.post_count(), 1)
