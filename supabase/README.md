# Supabase の作り直し方

新しいプロジェクトの SQL Editor で、番号順にそのまま実行する。

1. `001_schema.sql` … テーブルと基本の関数
2. `002_weapon_durability.sql` … 武器の使用回数と破壊
3. `003_uses_per_hit.sql` … 使用回数を「攻撃が当たるたび」に減らす
4. `004_reached_floor.sql` … その日たどり着いた階へ直通、持ち帰り量の制限を外す
5. `005_mithril.sql` … ミスリルの攻撃力を1つにつき4〜30に

その後、`index.html` の `SB_URL` と `SB_KEY`（publishable key）を新しいプロジェクトの値に書き換える。
