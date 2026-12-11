defmodule Notebook.Actions.ImportRecords do
  @moduledoc false
  use Issho.Action,
    name: "import_records",
    description: """
    Imports a CSV file (or tab- or semicolon-separated, as a spreadsheet or
    Notion exports it) into a database page, as the person you work for
    (they edit the page): its first row names the columns. A column of a
    field's name fills that field; another becomes a new field of the type
    its values have (numbers, money, percentages, dates, checkboxes, links,
    emails, selects, multi-selects), unless columns say otherwise. Values
    are taken as people write them (1,200.50, $12.50, 50%, December 31,
    2026, Yes, "UI, Docs"); a relation links records of its database by
    their titles, and a person field finds people by name or email. A value
    that does not fit its field is left empty, and the result lists it.
    All the records are added, or none.
    """

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:csv, :string,
    required: true,
    max_length: 5_000_000,
    description: "The file's text, its first row the columns' names"
  )

  arg(
    :columns,
    {:array,
     {:object,
      [
        {:column, :string, required: true, description: "The column's name, as the file has it"},
        {:field, :string, description: "The field it fills, by name or key"},
        {:type, {:enum, Enum.map(Notebook.Databases.field_types(), &elem(&1, 0))},
         description: "A new field's type"},
        {:skip, :boolean, description: "Leaves the column out"}
      ]}},
    description: "What columns become, where the file's own names and values do not say"
  )

  arg(:date_order, {:enum, ["mdy", "dmy"]},
    description: "How 03/04/2026 reads: month first (mdy, the default) or day first (dmy)"
  )

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, csv: csv} = args, invocation) do
    with {:ok, scope, page, collection} <- Actions.database(id, invocation) do
      opts = [date_order: if(args[:date_order] == "dmy", do: :dmy, else: :mdy)]

      case Notebook.Databases.import_csv(scope, page, collection, csv, args[:columns] || [], opts) do
        {:ok, result} -> {:ok, result}
        {:error, error} -> {:error, Actions.error(error)}
      end
    end
  end

  @impl Issho.Action
  def summary(%{records: records, skipped: skipped, fields: fields}) do
    %{
      "imported" => length(records),
      "fields_added" => fields,
      "left_empty" =>
        for(
          {row, column, message} <- Enum.take(skipped, 100),
          do: %{"row" => row, "column" => column, "why" => message}
        ),
      "left_empty_count" => length(skipped)
    }
  end

  @impl Issho.Action
  def event(%{page_id: id}, %{records: records}), do: %{page: id, count: length(records)}
end
