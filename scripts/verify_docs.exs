# Runs the code in the README, the tutorials and the notebooks.
#
#   cd examples/finance
#   MIX_ENV=test mix run ../../scripts/verify_docs.exs
#
# The finance examples need Decimal, so run it from the finance project.
#
# - Every ```elixir block runs.  Blocks in one file share variables and
#   aliases, as cells of a notebook do.
# - A ```text block states the result of the elixir block before it, written
#   as an Elixir term.  A different result is a failure.
# - To leave a block out, put `<!-- not run: reason -->` on the line before it.
# - Mix.install cells are skipped, and Kino is replaced with stand-ins: the
#   dependencies are already loaded, and there is no Livebook.

defmodule VerifyDocs do
  @root Path.expand("..", __DIR__)
  @patterns ["README.md", "docs/tutorials/*.md", "notebooks/*.livemd"]

  def run do
    unless Code.ensure_loaded?(ExSystolic.Examples.Finance.Book) do
      abort("run this script from examples/finance")
    end

    define_kino()
    results = @patterns |> Enum.flat_map(&paths/1) |> Enum.map(&verify/1)
    if :error in results, do: abort("documentation examples failed")
  end

  defp paths(pattern) do
    case @root |> Path.join(pattern) |> Path.wildcard() |> Enum.sort() do
      [] -> abort("no files match #{pattern}")
      paths -> paths
    end
  end

  defp verify(path) do
    name = Path.relative_to(path, @root)
    blocks = path |> File.read!() |> String.split("\n") |> blocks()
    start = %{binding: [], env: Code.env_for_eval(file: path), value: nil, ran: 0, checked: 0}

    case Enum.reduce_while(blocks, start, &step/2) do
      {:failed, line, message} ->
        IO.puts("FAILED #{name}:#{line}\n#{message}\n")
        :error

      %{ran: 0} ->
        IO.puts("FAILED #{name}: no code was run")
        :error

      done ->
        IO.puts("ok     #{name}: #{done.ran} blocks run, #{done.checked} results checked")
        :ok
    end
  end

  # Returns `{language, code, line of the first code line}` for each block.
  defp blocks(lines), do: lines |> Enum.with_index(1) |> outside(nil, [])

  defp outside([], _previous, acc), do: Enum.reverse(acc)

  defp outside([{"```" <> language, line} | rest], previous, acc) do
    {code, rest} = Enum.split_while(rest, fn {text, _line} -> not fence_end?(text) end)
    language = if skipped?(previous), do: "skipped", else: String.trim(language)
    block = {language, Enum.map_join(code, "\n", &elem(&1, 0)), line + 1}
    outside(Enum.drop(rest, 1), nil, [block | acc])
  end

  defp outside([{text, _line} | rest], _previous, acc), do: outside(rest, text, acc)

  defp fence_end?(text), do: String.trim_trailing(text) == "```"
  defp skipped?(previous), do: is_binary(previous) and previous =~ ~r/^<!-- not run: .+ -->$/

  defp step({"elixir", code, line}, acc) do
    if code =~ "Mix.install(", do: {:cont, acc}, else: evaluate(code, line, acc)
  end

  defp step({"text", expected, line}, acc) do
    {expected, _binding} = Code.eval_string(expected)

    if expected == acc.value do
      {:cont, %{acc | checked: acc.checked + 1}}
    else
      {:halt, {:failed, line, "expected: #{show(expected)}\nactual:   #{show(acc.value)}"}}
    end
  end

  defp step(_other, acc), do: {:cont, acc}

  defp evaluate(code, line, acc) do
    quoted = Code.string_to_quoted!(code, file: acc.env.file, line: line)

    {value, binding, env} =
      silently(fn -> Code.eval_quoted_with_env(quoted, acc.binding, acc.env) end)

    {:cont, %{acc | binding: binding, env: env, value: value, ran: acc.ran + 1}}
  rescue
    exception ->
      {:halt, {:failed, line, Exception.format(:error, exception, __STACKTRACE__)}}
  end

  # Discards what the examples print.
  defp silently(fun) do
    leader = Process.group_leader()
    {:ok, device} = StringIO.open("")
    Process.group_leader(self(), device)

    try do
      fun.()
    after
      Process.group_leader(self(), leader)
      StringIO.close(device)
    end
  end

  defp show(term), do: inspect(term, pretty: true, limit: :infinity, charlists: :as_lists)

  defp define_kino do
    unless Code.ensure_loaded?(Kino) do
      Code.eval_string("""
      defmodule Kino.Input do
        def number(_label, opts \\\\ []), do: opts[:default]
        def read(input), do: input
      end

      defmodule Kino.Mermaid do
        def new(source), do: source
      end
      """)
    end
  end

  defp abort(message) do
    IO.puts(:stderr, message)
    System.halt(1)
  end
end

VerifyDocs.run()
