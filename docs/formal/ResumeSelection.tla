------------------------- MODULE ResumeSelection -------------------------
EXTENDS Naturals
VARIABLES attempt, cursor, records, producers
Stages == 1..2
Init == /\ attempt = 1 /\ cursor = 1
        /\ records = [i \in Stages |-> 0]
        /\ producers = [i \in Stages |-> 0]
Step ==
    /\ cursor \in Stages
    /\ \E action \in {"reuse", "decision", "execute"}:
        /\ records' = [records EXCEPT ![cursor] =
                 IF action = "execute" THEN attempt ELSE @]
        /\ producers' = IF action \in {"reuse", "decision"}
                        THEN producers ELSE [producers EXCEPT ![cursor] = attempt]
    /\ cursor' = cursor + 1
    /\ UNCHANGED attempt
Resume == /\ cursor = 3 /\ attempt < 2 /\ attempt' = attempt + 1
          /\ cursor' = 1 /\ UNCHANGED <<records,producers>>
Done == /\ cursor = 3 /\ attempt = 2
        /\ UNCHANGED <<attempt,cursor,records,producers>>
Next == Step \/ Resume \/ Done
OriginalSelection == records = producers
=========================================================================
