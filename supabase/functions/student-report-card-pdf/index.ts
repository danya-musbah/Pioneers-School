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

function extensionOf(name: unknown) {
  const match = String(name || "").match(/\.([^.]+)$/);
  return match?.[1]?.toLowerCase() || "";
}

function safeErrorText(value: unknown) {
  return String(value || "")
    .replace(/https?:\/\/[^\s)"']+/gi, "[url]")
    .replace(/Bearer\s+\S+/gi, "Bearer [redacted]");
}

function logPipeline(
  stage: string,
  record: Record<string, unknown> | null,
  details: Record<string, unknown> = {},
  error?: unknown,
) {
  const cause = error instanceof Error ? error : null;
  console.error("[student-report-card-pdf]", {
    stage,
    report_card_attachment_id: record?.attachment_id || "",
    original_file_extension: extensionOf(record?.original_name),
    mime_type: record?.mime_type || "",
    ...details,
    ...(error
      ? {
          error_message: safeErrorText(
            cause?.message || (typeof error === "string" ? error : "request failed"),
          ),
          error_stack: cause?.stack
            ? safeErrorText(cause.stack)
            : "",
        }
      : {}),
  });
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

  let activeRecord: Record<string, unknown> | null = null;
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
      logPipeline(
        "report_card_rpc_failed",
        { attachment_id: attachmentId },
        { request_status: "failed" },
        recordsError,
      );
      return jsonError(request, "report_card_file_unavailable", 503);
    }
    const record = records.find(
      (item) => item?.attachment_id === attachmentId,
    );
    if (!record) {
      logPipeline("report_card_not_authorized", {
        attachment_id: attachmentId,
      });
      return jsonError(request, "report_card_not_authorized", 403);
    }
    activeRecord = record;
    logPipeline("report_card_resolved", record, {
      request_status: "succeeded",
    });
    if (
      record.bucket !== "attachments" ||
      typeof record.storage_path !== "string" ||
      !record.storage_path
    ) {
      logPipeline("storage_metadata_invalid", record, {
        request_status: "not_started",
      });
      return jsonError(request, "report_card_file_unavailable", 404);
    }
    if (reportCardFormat(record) !== "docx") {
      logPipeline("docx_format_check_failed", record, {
        request_status: "not_started",
      });
      return jsonError(request, "report_card_format_unsupported", 415);
    }

    if (!converterUrl || !converterAuthorization) {
      logPipeline("conversion_configuration_missing", record, {
        request_status: "not_started",
      });
      return jsonError(request, "conversion_unavailable", 503);
    }

    let endpoint: URL;
    try {
      endpoint = new URL(converterUrl);
    } catch (error) {
      logPipeline(
        "conversion_url_invalid",
        record,
        { request_status: "not_started" },
        error,
      );
      return jsonError(request, "conversion_unavailable", 503);
    }
    if (endpoint.protocol !== "https:" || endpoint.username || endpoint.password) {
      logPipeline("conversion_url_invalid", record, {
        request_status: "not_started",
      });
      return jsonError(request, "conversion_unavailable", 503);
    }

    logPipeline("storage_download_started", record, {
      request_status: "started",
    });
    const { data: source, error: storageError } = await caller.storage
      .from(record.bucket)
      .download(record.storage_path);
    if (storageError || !(source instanceof Blob)) {
      logPipeline(
        "storage_download_failed",
        record,
        {
          request_status: "failed",
          http_status: storageError?.status || null,
        },
        storageError || "Storage returned no file",
      );
      return jsonError(request, "report_card_file_unavailable", 404);
    }
    logPipeline("storage_download_completed", record, {
      request_status: "succeeded",
      http_status: 200,
      response_content_type: source.type || "",
      response_size_bytes: source.size,
    });
    if (source.size > MAX_DOCX_BYTES) {
      logPipeline("docx_size_limit_exceeded", record, {
        request_status: "failed",
        response_size_bytes: source.size,
        maximum_size_bytes: MAX_DOCX_BYTES,
      });
      return jsonError(request, "conversion_failed", 413);
    }
    const sourceBytes = new Uint8Array(await source.arrayBuffer());
    if (!hasZipSignature(sourceBytes)) {
      logPipeline("docx_signature_invalid", record, {
        request_status: "failed",
        response_size_bytes: sourceBytes.byteLength,
      });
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
    let conversionErrorMessage = "";
    let pdf: Uint8Array | null = null;
    logPipeline("conversion_request_started", record, {
      request_status: "started",
    });
    try {
      const converted = await fetch(endpoint, {
        method: "POST",
        headers: { Authorization: converterAuthorization },
        body: form,
        signal: controller.signal,
      });
      conversionStatus = converted.status;
      const responseContentType =
        converted.headers.get("Content-Type") || "";
      logPipeline("conversion_response_received", record, {
        request_status: converted.ok ? "succeeded" : "failed",
        http_status: converted.status,
        response_content_type: responseContentType,
      });
      if (converted.ok) {
        const contentLength = Number(
          converted.headers.get("Content-Length") || 0,
        );
        if (contentLength > MAX_PDF_BYTES) {
          await converted.body?.cancel();
          logPipeline("conversion_pdf_too_large", record, {
            http_status: converted.status,
            response_content_type: responseContentType,
            pdf_size_bytes: contentLength,
          });
          return jsonError(request, "conversion_failed", 502);
        }
        if (!/^application\/pdf(?:\s*;|$)/i.test(responseContentType)) {
          await converted.body?.cancel();
          logPipeline("conversion_invalid_content_type", record, {
            http_status: converted.status,
            response_content_type: responseContentType,
          });
          return jsonError(request, "pdf_invalid", 502);
        }
        pdf = new Uint8Array(await converted.arrayBuffer());
      } else if (/^application\/json(?:\s*;|$)/i.test(responseContentType)) {
        const errorBody = await converted.json().catch(() => null);
        conversionErrorMessage = safeErrorText(
          errorBody?.message || errorBody?.error || "",
        ).slice(0, 300);
      }
    } finally {
      clearTimeout(timeoutId);
    }
    if (conversionStatus < 200 || conversionStatus >= 300) {
      logPipeline("conversion_request_failed", record, {
        request_status: "failed",
        http_status: conversionStatus,
      }, conversionErrorMessage || undefined);
      return jsonError(
        request,
        conversionStatus === 400 || conversionStatus === 422
          ? "docx_corrupt"
          : "conversion_failed",
        502,
      );
    }
    if (!pdf || pdf.byteLength > MAX_PDF_BYTES) {
      logPipeline("conversion_pdf_size_invalid", record, {
        request_status: "failed",
        pdf_size_bytes: pdf?.byteLength || 0,
      });
      return jsonError(request, "conversion_failed", 502);
    }
    if (!hasPdfSignature(pdf)) {
      logPipeline("conversion_pdf_signature_invalid", record, {
        request_status: "failed",
        pdf_size_bytes: pdf.byteLength,
      });
      return jsonError(request, "pdf_invalid", 502);
    }
    logPipeline("conversion_pdf_validated", record, {
      request_status: "succeeded",
      response_content_type: "application/pdf",
      pdf_size_bytes: pdf.byteLength,
    });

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
  } catch (error) {
    logPipeline(
      "request_failed",
      activeRecord,
      { request_status: "failed" },
      error,
    );
    return jsonError(request, "conversion_failed", 502);
  }
});
