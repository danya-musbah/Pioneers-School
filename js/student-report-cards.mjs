function text(value) {
  if (value === null || value === undefined) return "";
  const result = String(value).trim();
  return /^(null|undefined)$/i.test(result) ? "" : result;
}

export function reportCardKey(record) {
  return `${text(record.academicYearId)}:${text(record.classId)}:${text(record.round)}:${text(record.attachmentId)}`;
}

export function isPdfReportCard(record) {
  const mimeType = text(record.mimeType).toLowerCase();
  const name = text(record.originalName).toLowerCase();
  return mimeType === "application/pdf" || name.endsWith(".pdf");
}

export function reportCardFilename(record) {
  const clean = (value) =>
    text(value)
      .replace(/[^\p{L}\p{N}_-]+/gu, "_")
      .replace(/^_+|_+$/g, "");
  const originalName = text(record.originalName);
  if (originalName && originalName.toLowerCase().endsWith(".pdf")) {
    return originalName;
  }
  const year = clean(record.academicYear) || "Academic_Year";
  const period = clean(record.examinationPeriod) || "Report_Card";
  return `${period}_${year}.pdf`;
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
    .map((record) => ({
      academicYearId: text(record.academic_year_id),
      academicYear: text(record.academic_year),
      classId: text(record.class_id),
      classLabel: "",
      round: text(record.round),
      examinationPeriod: text(record.examination_period),
      attachmentId: text(record.attachment_id),
      bucket: text(record.bucket),
      storagePath: text(record.storage_path),
      originalName: text(record.original_name),
      mimeType: text(record.mime_type),
      publishedAt: text(record.published_at),
    }))
    .sort((a, b) => {
      const year = b.academicYear.localeCompare(a.academicYear, "ar");
      if (year !== 0) return year;
      const classCompare = a.classId.localeCompare(b.classId, "ar");
      if (classCompare !== 0) return classCompare;
      return a.round.localeCompare(b.round, "en");
    });
}
