defmodule ExSchematron.CompilerTest do
  use ExUnit.Case, async: true

  alias ExSchematron.Compiler
  alias ExSchematron.Sch

  @sch """
  <schema xmlns="http://purl.oclc.org/dsdl/schematron"
    xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
    xmlns:xs="http://www.w3.org/2001/XMLSchema"
    xmlns:custom="http://www.example.org/custom"
    queryBinding="xslt2">
    <ns prefix="custom" uri="http://www.example.org/custom"/>
    <ns prefix="inv" uri="urn:invoice"/>

    <xsl:function name="custom:is-valid-id-format" as="xs:boolean">
      <xsl:param name="id" as="xs:string?"/>
      <xsl:sequence select="matches(normalize-space($id), '^[A-Za-z0-9+\\-_/]+$') and not(ends-with($id, ' '))"/>
    </xsl:function>

    <pattern id="P-IDS">
      <rule context="inv:Invoice/inv:ID">
        <assert test="string-length(.) le 10" flag="warning" id="LEN-1">
          Identifiant trop long : "<value-of select="."/>".
        </assert>
        <assert test="custom:is-valid-id-format(.)" id="FMT-1">Format invalide.</assert>
      </rule>
    </pattern>

    <pattern id="P-TOTALS">
      <rule context="inv:Invoice">
        <let name="lineSum" value="sum(inv:Line/xs:decimal(inv:Amount))"/>
        <assert test="$lineSum = inv:Total/xs:decimal(.)" id="SUM-1">
          Total incohérent : lignes = <value-of select="$lineSum"/>, total = <value-of select="inv:Total"/>.
        </assert>
        <report test="inv:Legacy" id="LEG-1">Élément hérité présent.</report>
      </rule>
      <rule context="inv:Invoice/inv:Type">
        <assert test=". = ('380', '389')" id="TYPE-1">Type inconnu.</assert>
      </rule>
    </pattern>
  </schema>
  """

  @valid """
  <inv:Invoice xmlns:inv="urn:invoice">
    <inv:ID>FAC-1</inv:ID>
    <inv:Type>380</inv:Type>
    <inv:Line><inv:Amount>0.10</inv:Amount></inv:Line>
    <inv:Line><inv:Amount>0.20</inv:Amount></inv:Line>
    <inv:Total>0.30</inv:Total>
  </inv:Invoice>
  """

  defmodule UseValidator do
    use ExSchematron, sch: Path.expand("../fixtures/schematron/minimal.sch", __DIR__)
  end

  defp compile_module!(name), do: ExSchematron.compile!(@sch, name)

  test "a conforming document yields no violation" do
    module = compile_module!(CompilerTestValid)
    assert module.validate(@valid) == []
  end

  test "violations carry rule id, message with value-of, and node path" do
    module = compile_module!(CompilerTestViolations)

    invalid =
      @valid
      |> String.replace("FAC-1", "IDENTIFIANT BEAUCOUP TROP LONG AVEC ESPACES")
      |> String.replace("<inv:Type>380</inv:Type>", "<inv:Type>999</inv:Type>")
      |> String.replace("<inv:Total>0.30</inv:Total>", "<inv:Total>0.31</inv:Total><inv:Legacy>x</inv:Legacy>")

    violations = module.validate(invalid)
    by_rule = Map.new(violations, fn violation -> {violation.rule, violation} end)

    assert map_size(by_rule) == 5

    assert %{type: :assert, flag: "warning", node: "/inv:Invoice[1]/inv:ID[1]"} = by_rule["LEN-1"]
    assert by_rule["LEN-1"].message =~ ~s(Identifiant trop long : "IDENTIFIANT BEAUCOUP TROP LONG AVEC ESPACES".)

    assert by_rule["FMT-1"]
    assert by_rule["TYPE-1"]
    assert %{type: :report} = by_rule["LEG-1"]

    # Decimal exactness: 0.1 + 0.2 = 0.3, so only the tampered total fails.
    assert by_rule["SUM-1"].message =~ "lignes = 0.3, total = 0.31"
  end

  test "the decimal sum check is exact, not floating point" do
    module = compile_module!(CompilerTestDecimal)
    assert [] = module.validate(@valid)
  end

  test "within a pattern only the first matching rule fires" do
    # inv:Invoice/inv:Type matches both P-TOTALS rules? No: contexts differ.
    # Guarantee instead that a node matched by rule 1 does not also run rule 2 of the same pattern.
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <pattern id="P">
        <rule context="inv:ID"><assert test="false()" id="FIRST">premier</assert></rule>
        <rule context="inv:Invoice/inv:ID"><assert test="false()" id="SECOND">second</assert></rule>
      </pattern>
    </schema>
    """

    module = ExSchematron.compile!(sch, CompilerTestFirstMatch)

    rules = for violation <- module.validate(@valid), do: violation.rule
    assert rules == ["FIRST"]
  end

  test "a pattern let shadows a schema let in its own pattern only" do
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <let name="foo" value="0"/>
      <pattern id="SHADOWING">
        <let name="foo" value="1"/>
        <rule context="inv:Invoice"><assert test="$foo = 1" id="INNER">inner</assert></rule>
      </pattern>
      <pattern id="OTHER">
        <rule context="inv:Invoice"><assert test="$foo = 0" id="OUTER">outer</assert></rule>
      </pattern>
    </schema>
    """

    module = ExSchematron.compile!(sch, CompilerTestLetShadowing)
    assert module.validate(@valid) == []
  end

  test "sch:name renders the context node name in the message" do
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <pattern id="P">
        <rule context="inv:Type">
          <report test="true()" id="NAME-1">Élément <name/>, type <name path="../inv:ID"/>.</report>
        </rule>
      </pattern>
    </schema>
    """

    module = ExSchematron.compile!(sch, CompilerTestSchName)
    assert [%{rule: "NAME-1", message: "Élément inv:Type, type FAC-1."}] = module.validate(@valid)
  end

  test "use ExSchematron injects validate/1 at compile time" do
    valid = ~s(<inv:Invoice xmlns:inv="urn:invoice"><inv:ID>FAC-1</inv:ID></inv:Invoice>)
    invalid = ~s(<inv:Invoice xmlns:inv="urn:invoice"><inv:ID>IDENTIFIANT TROP LONG</inv:ID></inv:Invoice>)

    assert UseValidator.validate(valid) == []
    assert [%{rule: "USE-LEN-1"}] = UseValidator.validate(invalid)
  end

  test "a runtime error in a rule becomes an :error violation, not a crash" do
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <pattern id="P">
        <rule context="inv:Invoice">
          <assert test="count(inv:Line) div count(inv:Missing) = 1" id="DIV-1">x</assert>
        </rule>
        <rule context="inv:ID">
          <assert test="matches(., '\\p{IsBasicLatin}+')" id="RX-1">x</assert>
        </rule>
      </pattern>
    </schema>
    """

    module = ExSchematron.compile!(sch, CompilerTestRuntimeErrors)
    violations = module.validate(@valid)
    by_message = Map.new(violations, fn violation -> {violation.message, violation.type} end)

    assert map_size(by_message) == 2
    assert Enum.any?(by_message, fn {message, type} -> type == :error and message =~ "division by zero" end)
    assert Enum.any?(by_message, fn {message, type} -> type == :error and message =~ "invalid regular expression" end)
  end

  test "unknown function raises at generation with the location" do
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <pattern id="P"><rule context="inv:ID"><assert test="frobnicate(.)" id="X">x</assert></rule></pattern>
    </schema>
    """

    assert_raise Compiler.Error, ~r/unsupported function frobnicate\/1 in check "X"/, fn ->
      sch |> Sch.parse!() |> Compiler.build_body!()
    end
  end

  describe "xsl:functions" do
    @functions_sch """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron"
      xmlns:xsl="http://www.w3.org/1999/XSL/Transform" xmlns:u="utils" queryBinding="xslt2">
      <ns prefix="inv" uri="urn:invoice"/>
      <ns prefix="u" uri="utils"/>
      <xsl:function name="u:outer">
        <xsl:param name="v"/>
        <xsl:sequence select="u:inner($v)"/>
      </xsl:function>
      <xsl:function name="u:inner">
        <xsl:param name="v"/>
        <xsl:sequence select="string-length($v) = 3"/>
      </xsl:function>
      <xsl:function name="u:unknown-builtin">
        <xsl:param name="v"/>
        <xsl:sequence select="frobnicate($v)"/>
      </xsl:function>
      <xsl:function name="u:choose">
        <xsl:param name="v"/>
        <xsl:choose><xsl:when test="true()"><xsl:sequence select="true()"/></xsl:when></xsl:choose>
      </xsl:function>
      <xsl:function name="u:duplicate">
        <xsl:param name="v"/>
        <xsl:variable name="v" select="1"/>
        <xsl:sequence select="$v"/>
      </xsl:function>
      <xsl:function name="u:nameless-param">
        <xsl:param/>
        <xsl:sequence select="true()"/>
      </xsl:function>
      <pattern id="P"><rule context="inv:ID"><assert test="u:outer(.)" id="X">x</assert></rule></pattern>
    </schema>
    """

    test "only the functions a rule reaches are compiled, the others may be unsupported" do
      module = ExSchematron.compile!(@functions_sch, CompilerTestReachableFunctions)

      assert function_exported?(module, :validate, 1)
      assert module.validate(~s(<inv:ID xmlns:inv="urn:invoice">ABC</inv:ID>)) == []
      assert [%{rule: "X"}] = module.validate(~s(<inv:ID xmlns:inv="urn:invoice">ABCD</inv:ID>))
    end

    test "an unsupported function body raises once a rule calls it, naming the caller" do
      sch = String.replace(@functions_sch, ~s{test="u:outer(.)"}, ~s{test="u:choose(.)"})

      assert_raise Compiler.Error, ~r/function u:choose, called in check "X": unsupported xsl:function body/, fn ->
        sch |> Sch.parse!() |> Compiler.build_body!()
      end
    end

    test "a duplicate variable in a function raises once a rule calls it" do
      sch = String.replace(@functions_sch, ~s{test="u:outer(.)"}, ~s{test="u:duplicate(.)"})

      assert_raise Sch.Error, ~r/variable \$v multiply defined in function u:duplicate/, fn ->
        sch |> Sch.parse!() |> Compiler.build_body!()
      end
    end

    test "a param without a name raises once a rule calls the function" do
      sch = String.replace(@functions_sch, ~s{test="u:outer(.)"}, ~s{test="u:nameless-param(.)"})

      assert_raise Compiler.Error, ~r/function u:nameless-param, called in check "X": missing attribute "name"/, fn ->
        sch |> Sch.parse!() |> Compiler.build_body!()
      end
    end

    test "an unsupported construct in a function reached through another one still raises" do
      sch = String.replace(@functions_sch, ~s{select="u:inner($v)"}, ~s{select="u:unknown-builtin($v)"})

      assert_raise Compiler.Error, ~r/unsupported function frobnicate\/1 in function u:unknown-builtin/, fn ->
        sch |> Sch.parse!() |> Compiler.build_body!()
      end
    end
  end

  describe "globals in xsl:functions" do
    defp globals_sch(lets, function_select, assert_test) do
      """
      <schema xmlns="http://purl.oclc.org/dsdl/schematron"
        xmlns:xsl="http://www.w3.org/1999/XSL/Transform" xmlns:u="utils" queryBinding="xslt2">
        <ns prefix="inv" uri="urn:invoice"/>
        <ns prefix="u" uri="utils"/>
        #{lets}
        <xsl:function name="u:f">
          <xsl:param name="v"/>
          <xsl:sequence select="#{function_select}"/>
        </xsl:function>
        <pattern id="constants"><let name="SUFFIX" value="'-X'"/></pattern>
        <pattern id="P"><rule context="inv:ID"><assert test="#{assert_test}" id="X">x</assert></rule></pattern>
      </schema>
      """
    end

    @id_doc ~s(<inv:ID xmlns:inv="urn:invoice">FAC-X</inv:ID>)

    test "a function reads schema lets and hoisted pattern lets" do
      sch = globals_sch(~s(<let name="PREFIX" value="'FAC'"/>), "$v = concat($PREFIX, $SUFFIX)", "u:f(string(.))")
      module = ExSchematron.compile!(sch, CompilerTestFunctionGlobals)

      assert module.validate(@id_doc) == []
      assert [%{rule: "X"}] = module.validate(String.replace(@id_doc, "FAC-X", "FAC-Y"))
    end

    test "a global may call a function reading the globals evaluated before it" do
      lets = ~s{<let name="PREFIX" value="'FAC'"/><let name="EXPECTED" value="u:f('-X')"/>}
      sch = globals_sch(lets, "concat($PREFIX, $v)", ". = $EXPECTED")
      module = ExSchematron.compile!(sch, CompilerTestGlobalCallsFunction)

      assert module.validate(@id_doc) == []
    end

    test "a global calling a function that reads a later global raises" do
      lets = ~s{<let name="EXPECTED" value="u:f('-X')"/><let name="PREFIX" value="'FAC'"/>}
      sch = globals_sch(lets, "concat($PREFIX, $v)", ". = $EXPECTED")

      assert_raise Compiler.Error, ~r/let \$EXPECTED calls u:f\(\), which reads \$PREFIX, not evaluated yet/, fn ->
        sch |> Sch.parse!() |> Compiler.build_body!()
      end
    end
  end

  test "undeclared namespace prefix raises at generation" do
    sch = """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <pattern id="P"><rule context="foo:Bar"><assert test="true()" id="X">x</assert></rule></pattern>
    </schema>
    """

    assert_raise Compiler.Error, ~r/undeclared namespace prefix "foo"/, fn ->
      sch |> Sch.parse!() |> Compiler.build_body!()
    end
  end

  @tag :tmp_dir
  test "rules whose test is always true compile without type warnings", %{tmp_dir: tmp_dir} do
    sch_path = Path.join(tmp_dir, "always_true.sch")

    File.write!(sch_path, """
    <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
      <pattern id="P-CONST">
        <rule context="Invoice">
          <assert test="." id="ALWAYS-1">Never reported.</assert>
          <report test="." id="ALWAYS-2">Always reported.</report>
        </rule>
      </pattern>
    </schema>
    """)

    source_path = Path.join(tmp_dir, "always_true.ex")

    File.write!(source_path, """
    defmodule ExSchematron.CompilerTest.AlwaysTrue do
      use ExSchematron, sch: #{inspect(sch_path)}
    end
    """)

    # The type checker only runs when modules go through the parallel compiler, as in a Mix project,
    # not on `Module.create/3`, so this compiles a source file the way a user's project would.
    assert {:ok, _modules, %{compile_warnings: [], runtime_warnings: []}} =
             Kernel.ParallelCompiler.compile([source_path], return_diagnostics: true)
  end
end
