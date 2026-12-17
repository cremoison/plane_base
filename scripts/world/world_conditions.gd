class_name WorldConditions
extends RefCounted
## Condizioni di volo in un punto e in un istante (reali o previste).

var wind := Vector2.ZERO ## km/h, verso cui soffia (x = est, y = sud)
var turbulence := 0.0 ## 0..1
var visibility := 1.0 ## 0..1
var temperature_c := 20.0
var density_ratio := 1.0 ## rispetto all'aria standard: < 1 = decolli piu' lunghi
var damage_rate := 0.0 ## cellula persa per ora
var no_fly := false
var hazards: Array[HazardDef] = []
