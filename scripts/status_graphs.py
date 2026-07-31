"""Generate CR status distribution charts by CR-Year and by Department.

Both charts are rendered with the same layout, palette and labelling so they can
be placed side by side in a status deck. Each chart has three aligned bands:

* all CRs per group, stacked by status;
* open CRs only, on their own scale, so the small statuses are readable;
* a count table, so every value is legible even when its bar segment is a sliver.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from matplotlib.patches import Patch
from matplotlib.ticker import MaxNLocator

from excel_report import build_workbook

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCE = REPO_ROOT / "data" / "cr_tracker.csv"
DEFAULT_OUTPUT = REPO_ROOT / "output"

STATUS_COLUMN = "Status"
YEAR_COLUMN = "CR-Year"
DEPT_COLUMN = "Dept."

# Order runs from "done" to "not started" so stacks read consistently.
STATUS_ORDER = [
    "Delivered",
    "UAT",
    "WIP",
    "Pending at Azentio",
    "Pending at OICL",
    "Hold",
]
CLOSED_STATUS = "Delivered"
OPEN_STATUSES = [status for status in STATUS_ORDER if status != CLOSED_STATUS]

STATUS_COLORS = {
    "Delivered": "#2E7D32",
    "UAT": "#1565C0",
    "WIP": "#F9A825",
    "Pending at Azentio": "#6A1B9A",
    "Pending at OICL": "#EF6C00",
    "Hold": "#78909C",
}

# Bar fills that are legible as a block are too light as small text on white.
STATUS_TEXT_COLORS = {
    **STATUS_COLORS,
    "WIP": "#A57500",
    "Hold": "#546E7A",
}

ACCENT = "#8C1D2C"  # legend/title accent, matches the existing report styling
BAR_WIDTH = 0.62
# A segment shorter than this share of its panel cannot hold a readable number;
# those values are read from the count table instead.
MIN_LABEL_SHARE = 0.045


def load_data(source: Path) -> pd.DataFrame:
    """Read the tracker export and keep only real CR rows."""
    df = pd.read_csv(source, dtype=str)
    df = df.dropna(how="all")

    for column in (STATUS_COLUMN, YEAR_COLUMN, DEPT_COLUMN):
        df[column] = df[column].str.strip()

    df = df[df[STATUS_COLUMN].notna() & (df[STATUS_COLUMN] != "")]

    unknown = sorted(set(df[STATUS_COLUMN]) - set(STATUS_ORDER))
    if unknown:
        raise ValueError(f"Unmapped status values found: {unknown}")

    return df


def build_pivot(df: pd.DataFrame, group_column: str, label_formatter=None) -> pd.DataFrame:
    """Count CRs per group per status."""
    group = df[group_column].fillna("Not specified").replace("", "Not specified")
    if label_formatter is not None:
        group = group.map(label_formatter)

    pivot = pd.crosstab(group, df[STATUS_COLUMN])
    return pivot.reindex(columns=STATUS_ORDER, fill_value=0)


def _style_panel(ax, ylabel: str, panel_title: str, xlim: tuple[float, float]) -> None:
    ax.set_facecolor("white")
    ax.set_xlim(*xlim)
    ax.set_ylabel(ylabel, fontsize=10, fontweight="bold", labelpad=8)
    ax.set_title(panel_title, fontsize=10.5, fontweight="bold", color="#37474F", loc="left", pad=6)
    ax.yaxis.set_major_locator(MaxNLocator(nbins=6, integer=True))
    ax.grid(axis="y", color="#E4E4E4", linewidth=0.7)
    ax.set_axisbelow(True)
    ax.set_xticks([])
    ax.tick_params(axis="y", labelsize=8.5)
    for side in ("top", "right", "bottom"):
        ax.spines[side].set_visible(False)
    ax.spines["left"].set_color("#BDBDBD")
    # Anchors the one and two CR bars, which are barely thicker than a rule.
    ax.axhline(0, color="#9E9E9E", linewidth=0.9, zorder=3)


def _draw_stack(ax, positions, frame: pd.DataFrame, statuses: list[str], ymax: float) -> None:
    """Stack one bar per group; label only the segments that can hold text."""
    bottoms = np.zeros(len(frame))
    for status in statuses:
        values = frame[status].to_numpy()
        # No edge line: a 1 CR segment is thinner than a stroke would be, and a
        # white border wipes it off the bar entirely.
        ax.bar(
            positions,
            values,
            bottom=bottoms,
            color=STATUS_COLORS[status],
            width=BAR_WIDTH,
            linewidth=0,
            label=status,
        )
        for position, value, bottom in zip(positions, values, bottoms):
            if value > 0 and value / ymax >= MIN_LABEL_SHARE:
                ax.text(
                    position,
                    bottom + value / 2,
                    f"{value:,}",
                    ha="center",
                    va="center",
                    color="white",
                    fontsize=8.5,
                    fontweight="bold",
                )
        bottoms += values


def _draw_count_table(ax, positions, pivot: pd.DataFrame, xlim, axis_label: str) -> None:
    """Excel style data table under the panels, one column per bar."""
    rows = STATUS_ORDER + ["Total"]
    ax.set_xlim(*xlim)
    ax.set_ylim(0, len(rows))
    ax.set_facecolor("white")

    for index in range(len(rows)):
        if index % 2 == 0:
            ax.axhspan(index, index + 1, color="#F5F5F5", zorder=0)

    totals = pivot.sum(axis=1)
    for row_index, row_name in enumerate(rows):
        y = len(rows) - row_index - 0.5
        values = totals if row_name == "Total" else pivot[row_name]
        for position, value in zip(positions, values):
            is_total = row_name == "Total"
            ax.text(
                position,
                y,
                f"{value:,}" if value else "-",
                ha="center",
                va="center",
                fontsize=8.5,
                fontweight="bold" if is_total else "normal",
                color="#212121" if value else "#BDBDBD",
            )

    ax.set_yticks([len(rows) - index - 0.5 for index in range(len(rows))])
    ax.set_yticklabels(rows, fontsize=8.5)
    for label, row_name in zip(ax.get_yticklabels(), rows):
        label.set_fontweight("bold")
        label.set_color("#212121" if row_name == "Total" else STATUS_TEXT_COLORS[row_name])

    ax.set_xticks(positions)
    rotation = 30 if max(len(str(name)) for name in pivot.index) > 6 else 0
    ax.set_xticklabels(pivot.index, fontsize=9.5, rotation=rotation, ha="right" if rotation else "center")
    ax.set_xlabel(axis_label, fontsize=10.5, fontweight="bold", labelpad=8)
    ax.tick_params(length=0)
    for spine in ax.spines.values():
        spine.set_visible(False)


def plot_status_chart(
    pivot: pd.DataFrame,
    title: str,
    subtitle: str,
    axis_label: str,
    legend_title: str,
    destination: Path,
    figsize: tuple[float, float] = (13, 9.6),
) -> None:
    positions = np.arange(len(pivot))
    xlim = (-0.6, len(pivot) - 0.4)
    totals = pivot.sum(axis=1)
    open_totals = pivot[OPEN_STATUSES].sum(axis=1)

    fig = plt.figure(figsize=figsize, dpi=150)
    fig.patch.set_facecolor("white")
    grid = fig.add_gridspec(
        3,
        1,
        height_ratios=[2.0, 1.25, 0.16 * (len(STATUS_ORDER) + 1)],
        hspace=0.22,
        left=0.135,
        right=0.845,
        top=0.9,
        bottom=0.11,
    )
    ax_all = fig.add_subplot(grid[0])
    ax_open = fig.add_subplot(grid[1])
    ax_table = fig.add_subplot(grid[2])

    all_ymax = max(totals.max() * 1.16, 1)
    _draw_stack(ax_all, positions, pivot, STATUS_ORDER, all_ymax)
    _style_panel(ax_all, "No. of CRs", "All CRs", xlim)
    ax_all.set_ylim(0, all_ymax)
    for position, total in zip(positions, totals):
        ax_all.text(
            position,
            total + all_ymax * 0.015,
            f"{total:,}",
            ha="center",
            va="bottom",
            fontsize=9,
            fontweight="bold",
            color="#212121",
        )

    open_ymax = max(open_totals.max() * 1.22, 1)
    _draw_stack(ax_open, positions, pivot[OPEN_STATUSES], OPEN_STATUSES, open_ymax)
    _style_panel(
        ax_open,
        "Open CRs",
        "Open CRs only, Delivered removed so the small statuses are readable"
        "  ·  label = open CRs (share of that bar's total)",
        xlim,
    )
    ax_open.set_ylim(0, open_ymax)
    for position, open_total, total in zip(positions, open_totals, totals):
        if open_total == 0:
            ax_open.text(
                position,
                open_ymax * 0.02,
                "0",
                ha="center",
                va="bottom",
                fontsize=8.5,
                color="#9E9E9E",
            )
            continue
        ax_open.text(
            position,
            open_total + open_ymax * 0.02,
            f"{open_total:,}\n({open_total / total:.0%})",
            ha="center",
            va="bottom",
            fontsize=8,
            fontweight="bold",
            color="#212121",
            linespacing=1.25,
        )

    _draw_count_table(ax_table, positions, pivot, xlim, axis_label)

    fig.suptitle(title, fontsize=16, fontweight="bold", color=ACCENT, x=0.135, ha="left", y=0.975)
    fig.text(0.135, 0.938, subtitle, fontsize=9.5, color="#5F6368", va="bottom")

    handles = [Patch(facecolor=STATUS_COLORS[status], label=status) for status in STATUS_ORDER]
    legend = fig.legend(
        handles=handles,
        title=legend_title,
        loc="upper left",
        bbox_to_anchor=(0.855, 0.9),
        frameon=True,
        fontsize=9,
        title_fontsize=9.5,
    )
    legend.get_title().set_fontweight("bold")
    legend.get_title().set_color("white")
    legend.get_title().set_backgroundcolor(ACCENT)
    legend.get_frame().set_edgecolor("#BDBDBD")

    fig.text(
        0.855,
        0.62,
        f"Total CRs: {int(totals.sum()):,}\nDelivered: {int(pivot[CLOSED_STATUS].sum()):,}"
        f"\nOpen: {int(open_totals.sum()):,}",
        fontsize=9,
        color="#37474F",
        va="top",
    )

    destination.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(destination, facecolor=fig.get_facecolor())
    plt.close(fig)


def with_grand_total(pivot: pd.DataFrame) -> pd.DataFrame:
    table = pivot.copy()
    table["Total"] = table.sum(axis=1)
    table.loc["Grand Total"] = table.sum()
    return table


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    df = load_data(args.source)

    year_pivot = build_pivot(df, YEAR_COLUMN, lambda value: f"CR-20{value}").sort_index()
    dept_pivot = build_pivot(df, DEPT_COLUMN)
    dept_pivot = dept_pivot.loc[dept_pivot.sum(axis=1).sort_values(ascending=False).index]

    plot_status_chart(
        year_pivot,
        title="CR Status by CR-Year",
        subtitle="Count of change requests in each status, split by the year the CR was raised",
        axis_label="CR-Year",
        legend_title="Status",
        destination=args.output / "status_by_cr_year.png",
    )

    plot_status_chart(
        dept_pivot,
        title="CR Status by Department",
        subtitle="Count of change requests in each status, split by the requesting department",
        axis_label="Department",
        legend_title="Status",
        destination=args.output / "status_by_department.png",
    )

    year_table = with_grand_total(year_pivot)
    dept_table = with_grand_total(dept_pivot)

    args.output.mkdir(parents=True, exist_ok=True)
    year_table.to_csv(args.output / "status_by_cr_year.csv")
    dept_table.to_csv(args.output / "status_by_department.csv")

    build_workbook(
        args.output / "cr_status_summary.xlsx",
        df=df,
        year_pivot=year_pivot,
        dept_pivot=dept_pivot,
        statuses=STATUS_ORDER,
        status_colors=STATUS_COLORS,
        status_column=STATUS_COLUMN,
    )

    print(f"Change requests analysed: {len(df):,}\n")
    print("Status by CR-Year\n")
    print(year_table.to_string())
    print("\nStatus by Department\n")
    print(dept_table.to_string())


if __name__ == "__main__":
    main()
