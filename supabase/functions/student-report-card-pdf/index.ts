// @ts-nocheck
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const DOCX_MIME =
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
const MAX_DOCX_BYTES = 30 * 1024 * 1024;
const MAX_PDF_BYTES = 60 * 1024 * 1024;
const CONVERSION_TIMEOUT_MS = 90_000;
const allowedOrigins = new Set([
  "https://pioneers-school.pages.dev",
  "http://localhost:8000",
  ...(Deno.env.get("CORS_ALLOWED_ORIGINS") || "")
    .split(",")
    .map((origin) => origin.trim())
    .filter(Boolean),
]);

function corsHeaders(request: Request) {
  const origin = request.headers.get("Origin") || "";
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers":
      "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
  if (origin && allowedOrigins.has(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
  }
  return headers;
}

function jsonError(request: Request, error: string, status: number) {
  return new Response(JSON.stringify({ error }), {
    status,
    headers: {
      ...corsHeaders(request),
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

function reportCardFormat(record: Record<string, unknown>) {
  const name = String(record.original_name || "").toLowerCase();
  const mimeType = String(record.mime_type || "").toLowerCase();
  const extension = name.endsWith(".docx")
    ? "docx"
    : name.endsWith(".pdf")
      ? "pdf"
      : "";
  const mime =
    mimeType === DOCX_MIME
      ? "docx"
      : mimeType === "application/pdf"
        ? "pdf"
        : "";
  return extension || mime || "unsupported";
}

function hasZipSignature(bytes: Uint8Array) {
  return (
    bytes.length >= 4 &&
    bytes[0] === 0x50 &&
    bytes[1] === 0x4b &&
    [0x03, 0x05, 0x07].includes(bytes[2]) &&
    [0x04, 0x06, 0x08].includes(bytes[3])
  );
}

function hasPdfSignature(bytes: Uint8Array) {
  const header = new TextDecoder().decode(bytes.subarray(0, 1024));
  return header.includes("%PDF-");
}

Deno.serve(async (request: Request) => {
  const origin = request.headers.get("Origin") || "";
  const headers = corsHeaders(request);
  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: origin && !headers["Access-Control-Allow-Origin"] ? 403 : 204,
      headers,
    });
  }
  if (origin && !headers["Access-Control-Allow-Origin"]) {
    return jsonError(request, "report_card_not_authorized", 403);
  }
  if (request.method !== "POST") {
    return jsonError(request, "conversion_failed", 405);
  }

  const authorization = request.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) {
    return jsonError(request, "report_card_not_authorized", 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const converterUrl = Deno.env.get("DOCX_CONVERTER_URL");
  const converterAuthorization = Deno.env.get(
    "DOCX_CONVERTER_AUTHORIZATION",
  );
  if (!supabaseUrl || !anonKey) {
    console.error("student-report-card-pdf is missing Supabase configuration");
    return jsonError(request, "report_card_file_unavailable", 503);
  }
  if (!converterUrl || !converterAuthorization) {
    console.error("student-report-card-pdf converter is not configured");
    return jsonError(request, "conversion_unavailable", 503);
  }

  let endpoint: URL;
  try {
    endpoint = new URL(converterUrl);
  } catch {
    console.error("student-report-card-pdf converter URL is invalid");
    return jsonError(request, "conversion_unavailable", 503);
  }
  if (endpoint.protocol !== "https:" || endpoint.username || endpoint.password) {
    console.error("student-report-card-pdf converter URL must use HTTPS");
    return jsonError(request, "conversion_unavailable", 503);
  }

  let payload: Record<string, unknown>;
  try {
    payload = await request.json();
  } catch {
    return jsonError(request, "report_card_not_authorized", 400);
  }
  const attachmentId = payload?.attachment_id;
  if (
    typeof attachmentId !== "string" ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
      attachmentId,
    )
  ) {
    return jsonError(request, "report_card_not_authorized", 400);
  }

  try {
    const token = authorization.slice("Bearer ".length);
    const caller = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await caller.auth.getUser(token);
    if (authError || !authData?.user) {
      return jsonError(request, "report_card_not_authorized", 401);
    }

    const { data: records, error: recordsError } = await caller.rpc(
      "student_portal_report_cards",
    );
    if (recordsError || !Array.isArray(records)) {
      console.error("student-report-card-pdf report-card RPC failed");
      return jsonError(request, "report_card_file_unavailable", 503);
    }
    const record = records.find(
      (item) => item?.attachment_id === attachmentId,
    );
    if (!record) {
      return jsonError(request, "report_card_not_authorized", 403);
    }
    if (
      record.bucket !== "attachments" ||
      typeof record.storage_path !== "string" ||
      !record.storage_path
    ) {
      return jsonError(request, "report_card_file_unavailable", 404);
    }
    if (reportCardFormat(record) !== "docx") {
      return jsonError(request, "report_card_format_unsupported", 415);
    }

    const { data: source, error: storageError } = await caller.storage
      .from(record.bucket)
      .download(record.storage_path);
    if (storageError || !(source instanceof Blob)) {
      return jsonError(request, "report_card_file_unavailable", 404);
    }
    if (source.size > MAX_DOCX_BYTES) {
      return jsonError(request, "conversion_failed", 413);
    }
    const sourceBytes = new Uint8Array(await source.arrayBuffer());
    if (!hasZipSignature(sourceBytes)) {
      return jsonError(request, "docx_corrupt", 422);
    }

    const form = new FormData();
    form.append(
      "files",
      new Blob([sourceBytes], { type: DOCX_MIME }),
      "report-card.docx",
    );
    const controller = new AbortController();
    const timeoutId = setTimeout(
      () => controller.abort(),
      CONVERSION_TIMEOUT_MS,
    );
    let conversionStatus = 0;
    let pdf: Uint8Array | null = null;
    try {
      const converted = await fetch(endpoint, {
        method: "POST",
        headers: { Authorization: converterAuthorization },
        body: form,
        signal: controller.signal,
      });
      conversionStatus = converted.status;
      if (converted.ok) {
        const contentLength = Number(
          converted.headers.get("Content-Length") || 0,
        );
        if (contentLength > MAX_PDF_BYTES) {
          await converted.body?.cancel();
          return jsonError(request, "conversion_failed", 502);
        }
        pdf = new Uint8Array(await converted.arrayBuffer());
      }
    } finally {
      clearTimeout(timeoutId);
    }
    if (conversionStatus < 200 || conversionStatus >= 300) {
      console.error("student-report-card-pdf conversion service rejected a file", {
        status: conversionStatus,
      });
      return jsonError(
        request,
        conversionStatus === 400 || conversionStatus === 422
          ? "docx_corrupt"
          : "conversion_failed",
        502,
      );
    }
    if (!pdf || pdf.byteLength > MAX_PDF_BYTES) {
      return jsonError(request, "conversion_failed", 502);
    }
    if (!hasPdfSignature(pdf)) {
      console.error("student-report-card-pdf conversion returned a non-PDF response");
      return jsonError(request, "conversion_failed", 502);
    }

    return new Response(pdf, {
      status: 200,
      headers: {
        ...corsHeaders(request),
        "Content-Type": "application/pdf",
        "Content-Disposition": 'inline; filename="report-card.pdf"',
        "Cache-Control": "no-store, private",
        "X-Content-Type-Options": "nosniff",
      },
    });
  } catch {
    console.error("student-report-card-pdf request failed");
    return jsonError(request, "conversion_failed", 502);
  }
});
