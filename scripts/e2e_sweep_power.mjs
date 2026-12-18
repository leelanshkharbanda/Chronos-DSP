import assert from "node:assert/strict";

export async function verifySweepPower({ context, page, server, checks }) {
  const button = (name) => page.getByRole("button", { name, exact: true });
  const powers = page.getByLabel("Transmitter powers (dBm)");
  const target = page.getByLabel("Transmitter to vary");
  await powers.fill("0, 25");
  await page.getByLabel("Base seeds (integers)").fill("91, 92");
  await button("Preview study").press("Enter");
  await page.locator("#sweep-error").filter({ hasText: "Choose one stable source key" }).waitFor();

  const options = await target.locator("option").allTextContents();
  assert(options.some((label) => /west \(tx-west\).*10 dBm saved/.test(label)));
  await target.selectOption("west");
  await button("Preview study").press("Enter");
  await page.locator("#sweep-case-count").filter({ hasText: "4 / 256" }).waitFor();
  await page.waitForFunction(() => document.activeElement?.id === "sweep-preview");
  assert.match(await page.locator("#sweep-power-axis").innerText(), /0, 25.*west \(tx-west\) only.*saved 10 dBm/);
  await button("Start study").press("Enter");
  await page.locator('#sweep-state[data-state="completed"]').waitFor();

  const path = new URL(page.url()).pathname;
  async function download(name) {
    const response = await context.request.get(new URL(path + "/download/" + name, server.grant).href);
    assert.equal(response.status(), 200);
    assert.match(response.headers()["cache-control"], /no-store/);
    return response;
  }

  const output = await (await download("results.json")).json();
  assert.equal(output.engine.engine, "native");
  assert.deepEqual(output.rows.map(({ tx_power_dbm, seed }) => [tx_power_dbm, seed]),
    [[0, 91], [0, 92], [25, 91], [25, 92]]);
  assert.deepEqual(output.summaries.map((point) => [point.tx_power_dbm, point.successful_seeds, point.complex_sample_count]),
    [[0, [91, 92], 672], [25, [91, 92], 672]]);
  assert(output.rows.every((row) =>
    row.tx_source_key === "west" && row.serving_source_key === "west" &&
    row.measurement.power_unit === "relative_linear"));
  const [low, high] = output.summaries.map((point) => point.experiment_sha256);
  assert.notEqual(low, high);
  assert.deepEqual(output.rows.map((row) => row.experiment_sha256), [low, low, high, high]);
  assert.deepEqual(output.rows[2].differences_from_source.tx_power_dbm, { from: 10, to: 25 });
  await button("Inspect case 3").press("Enter");
  await page.locator("#sweep-selected-id").filter({ hasText: output.rows[2].id }).waitFor();
  const detail = await page.locator(".sweep-detail").innerText();
  assert.match(detail, /TX power \(dBm\): 0 → 25/);
  assert.match(detail, /Same receiver, tick and base seed/);
  assert.equal(await page.locator("#sweep-selected-power").getAttribute("data-unit"), "relative_linear");
  assert.equal(await page.locator("#sweep-power-delta").getAttribute("data-reference-id"), output.rows[0].id);

  for (const [file, digests] of [["rows.csv", [low, low, high, high]], ["summary.csv", [low, high]]]) {
    const csv = (await (await download(file)).text()).trim().split("\r\n");
    assert.match(csv.shift(), /,tx_power_dbm,tx_source_key_json$/);
    assert.equal(csv.length, digests.length);
    csv.forEach((line, index) => {
      assert(line.includes("," + digests[index] + ","));
      assert(line.endsWith(',"""west"""'));
    });
  }
  checks.push("keyboard named TX power, matched comparison, native RF digests and raw/summary exports");
}
