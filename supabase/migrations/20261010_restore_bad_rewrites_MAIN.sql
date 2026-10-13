-- Run on MAIN. Restores stories whose voice rewrite lost citations or added
-- claims the original did not make. Restored rows go back to voice_version 0
-- so the rewrite job can try them again after the prompt and judge are fixed.
begin;

update public.narratives n
set narrative = b.narrative, voice_version = 0
from public.narratives_voice_backup b
where b.bin = n.bin
  and n.bin in (
    -- inline citations lost (56)
    '1000809','1000810','1000824','1007036','1008454','1014251','1015900','1016085',
    '1016226','1016920','1017939','1022629','1024716','1024826','1025451','1026886',
    '1027178','1027467','1029883','1034200','1035381','1036450','1043838','1044768',
    '1051374','1078701','1079146','1079215','1080751','1080798','1083181','1083874',
    '1087268','3054835','3054842','3055106','3059118','3059183','3326914','3327100',
    '3329891','3338402','3338996','3344982','3344998','3348863','3388339','3388341',
    '4000698','4002286','4002307','4002310','4005452','4431437','4437134','4532002',
    -- invented or shifted facts: "belonged", "demolished", invented dates
    '1000835','1006013','1031406','1034223','1055263','1081419','1090311',
    -- leaks: "the source", "supplied", "the record"
    '1001018','1003057','1088995','3030381','4001675','1019120','4191497','3064836',
    -- minor asides
    '1000830','1000047','1001606'
  );

commit;

-- Check: expect about 77 rows at voice_version 0 that are also in the backup.
-- select count(*) from public.narratives n join public.narratives_voice_backup b using (bin)
-- where n.voice_version = 0 and n.narrative = b.narrative;
