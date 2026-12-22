function text(value) {
  if (value === null || value === undefined) return "";
  const result = String(value).trim();
  return /^(null|undefined)$/i.test(result) ? "" : result;
}

export function reportCardKey(record) {
  return `${text(record.academicYearId)}:${text(record.classId)}:${text(record.round)}:${text(record.attachmentId)}`;
}

export function reportCardFormat(record) {
  const mimeType = text(record.mimeType).toLowerCase();
  const name = text(record.originalName).toLowerCase();
  const extensionFormat = name.endsWith(".pdf")
    ? "pdf"
    : name.endsWith(".docx")
      ? "docx"
      : "";
  const mimeFormat =
    mimeType === "application/pdf"
      ? "pdf"
      : mimeType ===
          "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        ? "docx"
        : "";

  return extensionFormat || mimeFormat || "unsupported";
}

export function isPdfReportCard(record) {
  return reportCardFormat(record) === "pdf";
}

export function reportCardFilename(record) {
  const clean = (value) =>
    text(value)
      .replace(/[^\p{L}\p{N}_-]+/gu, "_")
      .replace(/_+/g, "_")
      .replace(/^_+|_+$/g, "");
  const year = clean(text(record.academicYear).replace(/\//g, "-")) || "عام_دراسي";
  const period = clean(record.examinationPeriod) || "دور_امتحاني";
  return `صحيفة_النتيجة_${year}_${period}.pdf`;
}

export function mapPublishedReportCards(records) {
  if (!Array.isArray(records)) {
    throw new TypeError("Invalid published report cards response");
  }

  return records
    .filter((record) => {
      if (!record || typeof record !== "object") return false;
      if (Object.hasOwn(record, "match_status") && record.match_status !== "matched") {
        return false;
      }
      if (Object.hasOwn(record, "is_deleted") && record.is_deleted === true) {
        return false;
      }
      if (Object.hasOwn(record, "is_published") && record.is_published !== true) {
        return false;
      }
      return (
        text(record.academic_year_id) &&
        text(record.class_id) &&
        text(record.round) &&
        text(record.attachment_id) &&
        text(record.bucket) &&
        text(record.storage_path)
      );
    })
    .map((record) => {
      const classLabel = text(record.class_name);
      if (!classLabel) {
        throw new TypeError("student_portal:report_card_class_name_missing");
      }
      return {
        academicYearId: text(record.academic_year_id),
        academicYear: text(record.academic_year),
        classId: text(record.class_id),
        classLabel,
        round: text(record.round),
        examinationPeriod: text(record.examination_period),
        attachmentId: text(record.attachment_id),
        bucket: text(record.bucket),
        storagePath: text(record.storage_path),
        originalName: text(record.original_name),
        mimeType: text(record.mime_type),
        publishedAt: text(record.published_at),
      };
    })
    .sort((a, b) => {
      const year = b.academicYear.localeCompare(a.academicYear, "ar");
      if (year !== 0) return year;
      const classCompare = a.classId.localeCompare(b.classId, "ar");
      if (classCompare !== 0) return classCompare;
      return a.round.localeCompare(b.round, "en");
    });
}
