"""Build the CR status workbook: formatted tables plus native, editable Excel charts."""

from __future__ import annotations

from pathlib import Path

import pandas as pd
from openpyxl import Workbook
from openpyxl.chart import BarChart, Reference
from openpyxl.chart.label import DataLabelList
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.worksheet import Worksheet

ACCENT = "8C1D2C"
HEADER_TEXT = "FFFFFF"
GRID = "D9D9D9"
BAND = "F5F5F5"

COUNT_FORMAT = '#,##0;-#,##0;"-"'
PERCENT_FORMAT = "0%"

TITLE_FONT = Font(name="Calibri", size=15, bold=True, color=ACCENT)
SUBTITLE_FONT = Font(name="Calibri", size=10, color="5F6368")
TOTAL_FONT = Font(name="Calibri", size=11, bold=True)

THIN = Side(style="thin", color=GRID)
CELL_BORDER = Border(left=THIN, right=THIN, top=THIN, bottom=THIN)

# Columns of the tracker worth keeping for anyone who wants to re-pivot the data.
DATA_COLUMNS = [
    "Sl. No",
    "Issue ID",
    "Received Date",
    "CR-Year",
    "AMC_YEAR",
    "Received from",
    "Type",
    "Paid/Non Paid CR",
    "Priority (Showstopper/High/Medium/Low)",
    "Dept.",
    "Task Detail",
    "Status",
    "Stage",
    "Resource",
    "Ageing (Days)",
    "Ageing Slab",
]


def _write_title(sheet: Worksheet, title: str, subtitle: str) -> None:
    sheet["A1"] = title
    sheet["A1"].font = TITLE_FONT
    sheet["A2"] = subtitle
    sheet["A2"].font = SUBTITLE_FONT
    sheet.sheet_view.showGridLines = False

    sheet.page_setup.orientation = "landscape"
    sheet.page_setup.fitToWidth = 1
    sheet.page_setup.fitToHeight = 0
    sheet.sheet_properties.pageSetUpPr.fitToPage = True


def _write_table(
    sheet: Worksheet,
    pivot: pd.DataFrame,
    group_label: str,
    statuses: list[str],
    status_colors: dict[str, str],
    header_row: int,
) -> tuple[int, int]:
    """Write the count table and return (first data row, last data row)."""
    totals = pivot.sum(axis=1)
    open_totals = totals - pivot[statuses[0]]

    headers = [group_label, *statuses, "Total", "Open", "% Open"]
    for column_index, header in enumerate(headers, start=1):
        cell = sheet.cell(row=header_row, column=column_index, value=header)
        cell.font = Font(name="Calibri", size=10, bold=True, color=HEADER_TEXT)
        cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        cell.border = CELL_BORDER
        fill = status_colors.get(header, ACCENT).replace("#", "")
        cell.fill = PatternFill("solid", fgColor=fill)
    sheet.row_dimensions[header_row].height = 30

    first_data_row = header_row + 1
    for offset, group in enumerate(pivot.index):
        row = first_data_row + offset
        banded = offset % 2 == 1

        label_cell = sheet.cell(row=row, column=1, value=group)
        label_cell.font = Font(name="Calibri", size=10, bold=True)
        for column_index in range(1, len(headers) + 1):
            cell = sheet.cell(row=row, column=column_index)
            cell.border = CELL_BORDER
            if banded:
                cell.fill = PatternFill("solid", fgColor=BAND)

        for status_index, status in enumerate(statuses):
            cell = sheet.cell(row=row, column=2 + status_index, value=int(pivot.loc[group, status]))
            cell.number_format = COUNT_FORMAT
            cell.alignment = Alignment(horizontal="center")

        total_column = 2 + len(statuses)
        total_cell = sheet.cell(row=row, column=total_column, value=int(totals[group]))
        total_cell.number_format = COUNT_FORMAT
        total_cell.font = TOTAL_FONT
        total_cell.alignment = Alignment(horizontal="center")

        open_cell = sheet.cell(row=row, column=total_column + 1, value=int(open_totals[group]))
        open_cell.number_format = COUNT_FORMAT
        open_cell.alignment = Alignment(horizontal="center")

        share_cell = sheet.cell(
            row=row,
            column=total_column + 2,
            value=float(open_totals[group]) / float(totals[group]) if totals[group] else 0.0,
        )
        share_cell.number_format = PERCENT_FORMAT
        share_cell.alignment = Alignment(horizontal="center")

    last_data_row = first_data_row + len(pivot) - 1

    grand_row = last_data_row + 1
    sheet.cell(row=grand_row, column=1, value="Grand Total")
    for status_index, status in enumerate(statuses):
        sheet.cell(row=grand_row, column=2 + status_index, value=int(pivot[status].sum()))
    total_column = 2 + len(statuses)
    sheet.cell(row=grand_row, column=total_column, value=int(totals.sum()))
    sheet.cell(row=grand_row, column=total_column + 1, value=int(open_totals.sum()))
    sheet.cell(
        row=grand_row,
        column=total_column + 2,
        value=float(open_totals.sum()) / float(totals.sum()) if totals.sum() else 0.0,
    )
    for column_index in range(1, len(headers) + 1):
        cell = sheet.cell(row=grand_row, column=column_index)
        cell.font = Font(name="Calibri", size=10, bold=True, color=HEADER_TEXT)
        cell.fill = PatternFill("solid", fgColor="546E7A")
        cell.border = CELL_BORDER
        if column_index > 1:
            cell.alignment = Alignment(horizontal="center")
            cell.number_format = PERCENT_FORMAT if column_index == total_column + 2 else COUNT_FORMAT

    sheet.column_dimensions["A"].width = max(16, max(len(str(name)) for name in pivot.index) + 4)
    for column_index in range(2, len(headers) + 1):
        sheet.column_dimensions[get_column_letter(column_index)].width = 13

    return first_data_row, last_data_row


def _add_stacked_chart(
    sheet: Worksheet,
    title: str,
    header_row: int,
    first_data_row: int,
    last_data_row: int,
    first_status_column: int,
    last_status_column: int,
    colors: list[str],
    anchor: str,
    width: float,
    height: float,
    y_title: str,
    show_labels: bool,
) -> None:
    chart = BarChart()
    chart.type = "col"
    chart.grouping = "stacked"
    chart.overlap = 100
    chart.title = title
    chart.y_axis.title = y_title
    chart.gapWidth = 55

    data = Reference(
        sheet,
        min_col=first_status_column,
        max_col=last_status_column,
        min_row=header_row,
        max_row=last_data_row,
    )
    categories = Reference(sheet, min_col=1, min_row=first_data_row, max_row=last_data_row)
    chart.add_data(data, titles_from_data=True)
    chart.set_categories(categories)

    for series, color in zip(chart.series, colors):
        series.graphicalProperties.solidFill = color.replace("#", "")
        series.graphicalProperties.line.noFill = True

    if show_labels:
        chart.dataLabels = DataLabelList()
        chart.dataLabels.showVal = True
        chart.dataLabels.showSerName = False
        chart.dataLabels.showCatName = False
        chart.dataLabels.showLegendKey = False
        # Empty zero section: a status with no CRs would otherwise print a stray label.
        chart.dataLabels.numFmt = "#,##0;;"

    chart.legend.position = "b"
    chart.legend.overlay = False

    chart.width = width
    chart.height = height
    sheet.add_chart(chart, anchor)


def _write_breakdown_sheet(
    workbook: Workbook,
    sheet_name: str,
    title: str,
    subtitle: str,
    group_label: str,
    pivot: pd.DataFrame,
    statuses: list[str],
    status_colors: dict[str, str],
) -> None:
    sheet = workbook.create_sheet(sheet_name)
    _write_title(sheet, title, subtitle)

    header_row = 4
    first_data_row, last_data_row = _write_table(
        sheet, pivot, group_label, statuses, status_colors, header_row
    )

    chart_anchor_row = last_data_row + 4
    _add_stacked_chart(
        sheet,
        f"All CRs by status and {group_label}",
        header_row,
        first_data_row,
        last_data_row,
        first_status_column=2,
        last_status_column=1 + len(statuses),
        colors=[status_colors[status] for status in statuses],
        anchor=f"A{chart_anchor_row}",
        width=26,
        height=11,
        y_title="No. of CRs",
        # Delivered dwarfs the rest, so labels on the thin segments collide;
        # the table above the chart carries those counts.
        show_labels=False,
    )
    _add_stacked_chart(
        sheet,
        f"Open CRs only, Delivered removed, by {group_label}",
        header_row,
        first_data_row,
        last_data_row,
        first_status_column=3,
        last_status_column=1 + len(statuses),
        colors=[status_colors[status] for status in statuses[1:]],
        anchor=f"A{chart_anchor_row + 23}",
        width=26,
        height=11,
        y_title="Open CRs",
        show_labels=True,
    )


def _write_summary_sheet(
    workbook: Workbook,
    df: pd.DataFrame,
    statuses: list[str],
    status_colors: dict[str, str],
    status_column: str,
) -> None:
    sheet = workbook.create_sheet("Summary")
    _write_title(
        sheet,
        "Change Request Status Summary",
        "Source: CR tracker export. Rows without a status are blank tracker rows and are excluded.",
    )

    counts = df[status_column].value_counts()
    total = int(counts.sum())
    delivered = int(counts.get(statuses[0], 0))

    headline = [
        ("Total CRs", total),
        ("Delivered", delivered),
        ("Open", total - delivered),
    ]
    for offset, (label, value) in enumerate(headline):
        row = 4 + offset
        sheet.cell(row=row, column=1, value=label).font = Font(name="Calibri", size=11, bold=True)
        cell = sheet.cell(row=row, column=2, value=value)
        cell.font = TOTAL_FONT
        cell.number_format = COUNT_FORMAT

    header_row = 9
    for column_index, header in enumerate(["Status", "CRs", "% of total"], start=1):
        cell = sheet.cell(row=header_row, column=column_index, value=header)
        cell.font = Font(name="Calibri", size=10, bold=True, color=HEADER_TEXT)
        cell.fill = PatternFill("solid", fgColor=ACCENT)
        cell.alignment = Alignment(horizontal="center")
        cell.border = CELL_BORDER

    for offset, status in enumerate(statuses):
        row = header_row + 1 + offset
        value = int(counts.get(status, 0))
        label_cell = sheet.cell(row=row, column=1, value=status)
        label_cell.font = Font(name="Calibri", size=10, bold=True, color=HEADER_TEXT)
        label_cell.fill = PatternFill("solid", fgColor=status_colors[status].replace("#", ""))
        count_cell = sheet.cell(row=row, column=2, value=value)
        count_cell.number_format = COUNT_FORMAT
        count_cell.alignment = Alignment(horizontal="center")
        share_cell = sheet.cell(row=row, column=3, value=value / total if total else 0.0)
        share_cell.number_format = PERCENT_FORMAT
        share_cell.alignment = Alignment(horizontal="center")
        for column_index in range(1, 4):
            sheet.cell(row=row, column=column_index).border = CELL_BORDER

    sheet.column_dimensions["A"].width = 24
    sheet.column_dimensions["B"].width = 12
    sheet.column_dimensions["C"].width = 12

    sheet["A18"] = "Sheets"
    sheet["A18"].font = Font(name="Calibri", size=11, bold=True)
    guide = [
        ("Status by CR-Year", "Counts and charts split by the year the CR was raised"),
        ("Status by Dept", "Counts and charts split by the requesting department"),
        ("CR Data", "The CRs behind the numbers, filterable, one row per CR"),
    ]
    for offset, (name, description) in enumerate(guide):
        row = 19 + offset
        sheet.cell(row=row, column=1, value=name).font = Font(name="Calibri", size=10, bold=True)
        sheet.cell(row=row, column=2, value=description).font = Font(name="Calibri", size=10)


def _write_data_sheet(workbook: Workbook, df: pd.DataFrame) -> None:
    sheet = workbook.create_sheet("CR Data")
    columns = [column for column in DATA_COLUMNS if column in df.columns]
    frame = df[columns]

    for column_index, header in enumerate(columns, start=1):
        cell = sheet.cell(row=1, column=column_index, value=header)
        cell.font = Font(name="Calibri", size=10, bold=True, color=HEADER_TEXT)
        cell.fill = PatternFill("solid", fgColor=ACCENT)
        cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)

    for row_offset, record in enumerate(frame.itertuples(index=False), start=2):
        for column_index, value in enumerate(record, start=1):
            sheet.cell(row=row_offset, column=column_index, value="" if pd.isna(value) else value)

    sheet.freeze_panes = "A2"
    sheet.auto_filter.ref = f"A1:{get_column_letter(len(columns))}{len(frame) + 1}"
    sheet.page_setup.orientation = "landscape"
    sheet.page_setup.fitToWidth = 1
    sheet.page_setup.fitToHeight = 0
    sheet.sheet_properties.pageSetUpPr.fitToPage = True
    sheet.print_title_rows = "1:1"
    for column_index, header in enumerate(columns, start=1):
        width = 45 if header == "Task Detail" else min(max(len(header) + 4, 12), 22)
        sheet.column_dimensions[get_column_letter(column_index)].width = width


def build_workbook(
    destination: Path,
    df: pd.DataFrame,
    year_pivot: pd.DataFrame,
    dept_pivot: pd.DataFrame,
    statuses: list[str],
    status_colors: dict[str, str],
    status_column: str,
) -> None:
    workbook = Workbook()
    workbook.remove(workbook.active)

    _write_summary_sheet(workbook, df, statuses, status_colors, status_column)
    _write_breakdown_sheet(
        workbook,
        "Status by CR-Year",
        "CR Status by CR-Year",
        "Count of change requests in each status, split by the year the CR was raised",
        "CR-Year",
        year_pivot,
        statuses,
        status_colors,
    )
    _write_breakdown_sheet(
        workbook,
        "Status by Dept",
        "CR Status by Department",
        "Count of change requests in each status, split by the requesting department",
        "Department",
        dept_pivot,
        statuses,
        status_colors,
    )
    _write_data_sheet(workbook, df)

    destination.parent.mkdir(parents=True, exist_ok=True)
    workbook.save(destination)
