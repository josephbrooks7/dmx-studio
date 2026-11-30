# Clothing in motion — reference (from Joseph, 2026-11-30)

Source: DMX_Studio_Performer_Clothing_Physics.pdf. Text kept here so code can cite it.

```
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 01


 Clothing in motion
 Implementation reference for Claude and the DMX Studio character creator. Scope: adult characters,
 everyday garments, tailored clothing and stage costumes. The objective is believable changes in
 coverage, silhouette, folds and garment position without arbitrarily scaling clothing meshes.


 Four distinct mechanisms
 Elastic extension — Fibers or knitted loops extend under tension and recover when unloaded. A fitted
 stretch shirt may genuinely lengthen locally when the wearer reaches.

 Geometric redistribution — Fabric slides, unfolds or changes orientation. A shirt hem rises when the
 arms lift because fabric is drawn toward the shoulders, even when its material length remains
 unchanged.

 Compression and buckling — Fabric on the inside of a bending joint has excess length and forms folds;
 the outside becomes taut. A trouser knee illustrates both effects simultaneously.

 Dynamic drape — Gravity, acceleration, friction and inertia cause loose fabric to swing, lag, settle or
 cling. A skirt can appear shorter in projection while swinging outward without losing material length.


 Body and garment independence
 Use the actual posed body surface, not gender labels, to determine tension and clearance. Chest, bust,
 shoulder breadth, waist, hips, thighs, limb lengths and posture change the available ease. Preserve
 user-adjusted body proportions and garment construction. A garment marketed for men or women may
 be worn by any character; its pattern and fit determine behavior.


 Length is not one variable
 Track rest seam length, current surface arc length, vertical projected length, hem position relative to
 anatomical landmarks, and visible skin or underlayer coverage separately. A sleeve may ride up 3 cm
 while its seam length stays nearly constant. Never implement this as a global sleeve scale.




DMX Studio | Clothing movement reference                                                                   1
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 02


 Body movement and garment
 response
 Arms raised overhead — Shoulder and underarm fabric is pulled upward; shirt hem may rise, sleeves
 may migrate toward the shoulder, and fitted tops may expose the waist. Gussets, raglan sleeves and
 generous armholes can reduce binding.

 Arms reaching forward — Upper back fabric becomes taut across the shoulder blades; front chest
 fabric can relax. Jacket cuffs may retreat from the wrists; a tucked shirt can pull against its waistband.

 Elbow flexion — Outer elbow requires more surface length; inner elbow gathers. Tight sleeves may pull
 the cuff upward, while loose sleeves form deeper folds.

 Torso bending forward — Back of shirt or jacket lengthens along the curved body; front waist
 compresses. An untucked rear hem may rise and reveal the lower back; front fabric may bunch.

 Torso twisting or side bending — Diagonal tension lines cross the torso. One side hem rises while the
 opposite side may hang lower. A fitted dress may rotate slightly around the hips.

 Sitting — Hip and knee flexion draw trouser legs upward, exposing ankles or socks. Waistbands can
 shift; shirts bunch at the abdomen. Skirts may ride up or spread across the thighs depending on fit and
 seat friction.

 Squatting or lunging — Seat and outer knees become taut, inner knees and hip creases compress. A
 short or tight skirt can migrate upward or restrict stride. Stretch panels and gussets accommodate motion.

 Walking, running and jumping — Alternating leg motion creates asymmetrical folds; loose hems lag
 behind acceleration. On landing, fabric overshoots and settles. A long coat or dress may flare and then
 return.

 Breathing and posture changes — Chest and abdomen expand subtly, changing tension in fitted
 clothing. Shoulder elevation, slouching and pelvic tilt alter drape and hem alignment even during idle
 animation.




DMX Studio | Clothing movement reference                                                                      2
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 03


 Tops, sleeves and outerwear
 Men’s fitted T-shirt — Stretch jersey follows chest and upper arms. Overhead reach can lift the bottom
 hem and tighten the underarm. A muscular chest can consume front length and alter the resting hem.

 Women’s fitted T-shirt or crop top — Bust projection can increase the front fabric path. Reaching may
 raise the hem and expose more midriff; a crop top starts with less coverage. Do not flatten the bust to fit
 the garment.

 Button-down shirt or blouse — Woven fabric has limited stretch; reaching creates back tension and
 diagonal folds. Buttons and placket constrain motion. A blouse with darts or gathers redistributes ease
 differently from a straight-cut shirt.

 Oversized tee or sweatshirt — Extra ease absorbs initial motion. Dropped shoulders and loose sleeves
 produce hanging folds; the hem can swing independently. Ribbed cuffs may anchor at the wrist or slide
 when friction is overcome.

 Blazer or tailored jacket — Structured shoulders, lining and interfacing resist deformation. Reaching
 can pull the back and raise cuffs; buttoned fronts constrain movement more than open fronts. Vents open
 during sitting or long strides.

 Tank top, camisole or halter — Straps anchor at shoulders or neck. Armhole shape controls side
 coverage; loose fabric may swing away from the torso. Elastic or fitted bands can resist upward
 migration.

 Bodysuit or tucked shirt — Lower attachment limits hem migration. Tension transfers to torso, crotch or
 waistband. A tucked shirt can gradually pull out if available tuck depth is exhausted; a bodysuit should not
 behave like a free hem.

 Long coat or open cardigan — Upper attachment follows shoulders while lower panels swing and
 collide with thighs. Open fronts separate during turns; heavier materials generally lag and settle more
 slowly.


 Sleeve construction matters
 Store sleeve length, armhole shape, cuff circumference, cuff elasticity, shoulder seam location and
 attachment type. Rolled sleeves need a stable folded cuff with thickness; bell sleeves need free lower
 edges and collision with hands and instruments.




DMX Studio | Clothing movement reference                                                                        3
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 04


 Pants, skirts and dresses
 Skinny jeans or fitted trousers — Small ease makes knee and seat tension visible. Sitting often raises
 the ankle hem; stretch denim can extend locally. Narrow openings may catch on boots or calves.

 Straight-leg jeans and chinos — Moderate ease permits sliding and folds. Knees crease during sitting;
 hems may rise enough to expose socks. A longer inseam creates stacking at the shoe when standing.

 Wide-leg pants and flared trousers — Large openings move around the ankle and shoe. Swing and
 inertia dominate; fabric can temporarily reveal footwear. Long hems need floor and shoe collision.

 Joggers and leggings — Jogger cuffs can anchor at ankles, causing fabric to bunch above them.
 Leggings follow body contours with elastic extension; waistband grip and recovery matter during squats.

 Shorts — Hip flexion may draw leg openings upward; wide shorts can flare, while fitted shorts stretch
 and migrate. Inseam length and thigh circumference determine coverage.

 Pencil skirt — Limited circumference restricts stride; slit or vent permits separation. Sitting may shift the
 hem upward. Model realistic movement limits or garment deformation rather than clipping through legs.

 Pleated or A-line skirt — Pleats open with motion and close at rest. A-line fullness allows more stride;
 spinning causes outward flare. Hem position is not uniform around the circumference.

 Bodycon dress — Elastic fabric follows bust, waist and hips. Repeated steps may cause upward
 migration depending on friction and fit. Maintain local tension and realistic recovery rather than shrinking
 the whole dress.

 Maxi dress or gown — Long free panels interact with legs, shoes and floor. Slits allow independent
 panel motion. A train needs additional floor friction and collision; fast turns can produce delayed swing.


 Waistband and footwear interaction
 High-rise and low-rise garments have different anchor locations. Simulate belts, elastic waistbands and
 drawstrings as constraints with controlled slip. Pants tucked into boots are constrained inside the shaft;
 pants worn over boots collide with the outer shaft. Sock visibility follows the actual gap between shoe
 collar and moving hem.




DMX Studio | Clothing movement reference                                                                         4
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 05


 Material and fit parameters
 The following values are illustrative simulation starting points, not measured textile standards. Calibrate
 each asset using real fabric samples or reference video. Extension refers to reversible engineering strain
 under a chosen representative load; it is not a universal maximum.

 Rigid woven denim / suiting — Trial extension 1–4%; relatively high stretch resistance, moderate to
 high bending resistance. Tailoring, lining and seams may further constrain motion.

 Stretch denim / stretch woven — Trial extension 5–20% in the more elastic direction; retain directional
 differences and recovery.

 Cotton jersey — Trial extension 10–35%; generally softer bending, visible drape and moderate recovery
 depending on construction.

 Elastane-rich performance knit — Trial extension 25–70%; high recoverable extension, close fit,
 stronger contact with body.

 Chiffon or lightweight woven — Trial extension 1–5% along principal yarn directions; low bending
 resistance and low mass. Bias direction may deform more through shear.

 Leather or coated fabric — Trial extension 1–8%; often higher bending resistance, prominent creases
 and limited drape. Actual properties vary greatly.


 Required asset metadata
 Rest mesh and seam lengths; warp/weft or knit axes; stretch and shear compliance; bending stiffness;
 areal mass; thickness; damping; static/dynamic friction; recovery; seam stiffness; lining; attachment
 regions; ease by body zone; collision layers; hem and cuff landmarks; permitted slip and coverage
 constraints.


 Fit and ease
 Ease = garment circumference minus body circumference at a matching landmark. Positive ease permits
 slack; negative ease requires elastic extension or compression. For example, a 100 cm chest inside a
 106 cm shirt has 6 cm positive ease; a 94 cm stretch garment on that chest requires approximately 6.4%
 circumferential extension if uniformly distributed. Real garments distribute tension unevenly.




DMX Studio | Clothing movement reference                                                                       5
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 06


 Illustrative movement measurements
 Use these as initial animation test scenarios for an adult avatar, not population averages or guaranteed
 garment behavior. Measure from neutral standing pose in centimeters; positive rise means movement
 toward the torso or head.

 Movement / garment                  Trial displacement        Expected response

 Overhead reach / untucked tee       Hem rise 3–12 cm          Underarm tension; waist exposure

 Forward reach / blazer              Cuff retreat 1–5 cm       Taut upper back

 Elbow bend / long sleeve            Cuff retreat 0–4 cm       Inner folds; outer tension

 Sitting / straight trousers         Ankle hem rise 2–8 cm     Sock exposure; knee creases

 Sitting / fitted skirt              Hem rise 2–10 cm          Thigh contact; fabric redistribution

 Side bend / loose shirt             Side hem rise 1–6 cm      Asymmetric drape

 Deep squat / stretch jeans          Local strain 5–20%        Seat and outer knee tension


 Measurement protocol
 Record body dimensions, garment rest dimensions, material, pose angles, anchor state and camera
 orientation. Measure left and right separately. Test at multiple heights, body shapes and garment sizes. A
 5 cm rise in one asset must not become a hard-coded rule for all garments.




DMX Studio | Clothing movement reference                                                                      6
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 07


 Implementation and validation
 Recommended simulation pipeline
 1. Fit — Morph garment to the neutral body while preserving construction and intended ease. Resolve
 initial intersections before animation.

 2. Pose — Update skeleton and body morphs, including breathing. Use continuous collision proxies for
 shoulders, elbows, hips, knees, hands and footwear.

 3. Solve — Use position-based or extended position-based dynamics with directional stretch, shear,
 bending, seam and attachment constraints. Apply gravity, inertia and friction; permit controlled sliding.

 4. Layer — Resolve body, underwear/base layers, outer clothing, accessories and instruments in
 consistent collision order. Avoid z-fighting and interpenetration.

 5. Render — Use simulated geometry for large folds and silhouette; use strain-driven wrinkle normals for
 fine detail. Preserve material texture scale and UV continuity.

 6. Recover — Maintain simulation state across frames. Allow elastic recovery, damping and persistent
 creases where appropriate; reset safely on teleport or outfit change.


 Stage performer scenarios
 Singer: microphone reach, overhead gestures, torso lean and breathing. Guitarist: strap contact, bent
 elbows, instrument-body collision and asymmetric stance. Keyboardist: seated hip flexion and forward
 reach. Drummer: repeated shoulder/elbow motion, seated trouser folds and pedal movement. Dancer:
 turns, jumps, lunges and rapid direction changes; test loose costume panels and fitted stretchwear
 separately.


 Acceptance criteria
 No persistent body penetration, explosive cloth motion, arbitrary global scaling, or permanent hem drift
 without a physical cause. Seams remain connected. Garment coverage changes continuously, folds
 respond to joint motion, and clothing settles naturally after movement. Test neutral, reach, sit, squat,
 walk, spin and return-to-idle on varied body shapes. Use fixed simulation steps and substeps as needed;
 lower-detail distant avatars may use pose-driven corrective shapes rather than full cloth simulation.

 Evidence status: This is an engineering design guide based on general garment mechanics. Numerical
 ranges are proposed tuning examples, not independently sourced experimental data. Validate against
 physical garments before treating them as production defaults.




DMX Studio | Clothing movement reference                                                                     7
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 08



  Airflow and fabric response
  Physical principles
  Wind changes garment shape through pressure and drag, not automatic changes to its rest length.
  Free hems, sleeves, ties and open panels can lift, trail, twist or flutter. Anchored seams and fitted
  waistbands should remain attached. Fabric may appear shorter as a hem lifts or longer as folds unfold.

  Response depends on areal mass, bending stiffness, weave, permeability, stretch, damping, exposed
  area, garment ease and moisture. Fiber name alone is insufficient: silk chiffon and silk satin behave
  differently.

  Light and flowing materials
  Chiffon, georgette and organza: lightweight scarves, sheer sleeves, skirts and costume overlays
  respond readily to gentle airflow. Chiffon drapes and ripples; stiffer organza tends to form larger, more
  structured waves.

  Silk or polyester satin, rayon and viscose: loose blouses, slip dresses and flowing shirts may form
  smooth traveling folds and stream behind the wearer. Heavier satin reacts more slowly than a sheer
  fabric.

  Medium and heavy materials
  Cotton jersey and linen: loose T-shirts, button-down shirts and wide trousers move at free edges.
  Linen often forms angular folds; jersey stretches and recovers.

  Denim, wool suiting, leather and heavy canvas: fitted jeans and structured jackets generally show
  limited displacement in light breezes. Open coat fronts, long tails and wide legs can swing substantially
  in stronger wind.

  Elastane blends and fitted performance wear: leggings, fitted tops and bodysuits largely follow the
  body; exposed loose panels and straps may flutter. Stretchiness does not imply strong wind response.




DMX Studio | Clothing movement reference                                                                      8
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 09



  Environmental and stage scenarios
  Airflow presets (illustrative tuning values)
  Still room: 0-0.3 m/s. Gravity, breathing and body motion dominate. Avoid continuous artificial flutter.

  Indoor ventilation or gentle breeze: 0.3-2 m/s. Loose scarves and sheer hems show subtle
  movement; fitted denim remains nearly still.

  Outdoor breeze or moderate stage fan: 2-5 m/s. Loose shirts billow, skirt panels lift or trail, and
  open jackets move directionally.

  Strong local fan or gust: 5-10 m/s. Lightweight panels can stream and flap; heavy coat tails may
  swing. These are example local air speeds at the garment, not fan specifications or guaranteed
  displacement thresholds.

  Direction, distance and motion
  A front fan pushes loose panels backward and can press fabric against the front of the body; a rear fan
  reverses the effect. Side airflow creates asymmetric folds. Upward airflow can lift free hems. Fan jets
  spread and generally weaken with distance; body and instruments shelter downstream fabric.

  Outdoor gusts vary in speed and direction. A walking or spinning performer experiences relative airflow
  even in a still room. Combine ambient wind with local body and cloth velocity rather than adding a
  separate arbitrary flutter animation.

  Male and female outfit examples
  Menswear: an open silk shirt streams behind a singer; a loose cotton tee ripples at the hem; a blazer
  moves mainly at its open fronts and vents; wide trousers flutter near the ankles.

  Womenswear: a chiffon skirt lifts and trails; a satin dress develops moving folds; a fitted bodysuit stays
  close to the torso; a long coat swings at its hem. These behaviors apply to any wearer of the same
  garment construction.

  Rain, humidity and temperature
  Wet absorbent cloth can gain mass, cling to the body, change friction and lose some flutter;
  water-resistant shells may respond differently. Humidity and temperature can affect certain fibers, but
  do not apply a universal shrinkage rule. Model wetness separately from wind and validate per material.




DMX Studio | Clothing movement reference                                                                       9
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 10



  Implementation for DMX Studio
  Material and environment parameters
  Store per garment or panel: areal density (kg/m²), directional stretch compliance, bending compliance,
  damping, permeability, drag coefficient, friction, wetness response, seam anchors and collision
  thickness. Expose wind direction, speed (m/s), gust amplitude, turbulence scale, fan origin, cone angle
  and falloff.

  Compute relative velocity as local air velocity minus cloth velocity. A simplified normal pressure model
  is F = 0.5 × air density × drag coefficient × area × |v·n| × (v·n) × n, where n is the unit surface normal.
  Use SI units and tune effective drag for porous fabrics; optional tangential drag models skin friction.
  Distribute triangle forces to vertices.

  Simulation behavior
  Use fixed time steps with substeps, continuous body collision and self-collision. Maintain seam lengths
  and attachments; allow controlled sliding and folding. Apply spatially correlated turbulence instead of
  independent random vertex noise. Smooth fan activation and shutdown; allow inertia and damping to
  settle fabric naturally.

  Account for shielding by the body, outer garments, instruments and stage objects. Do not apply
  identical airflow to hidden inner layers. For distant characters use directional pose correctives or
  reduced cloth meshes; preserve silhouette and avoid excessive flutter.

  Validation and acceptance
  Test identical poses in still air and at 1, 3 and 7 m/s, with front, side, rear and upward airflow. Compare
  lightweight chiffon, cotton jersey, denim and a fitted stretch garment. Record hem displacement (cm),
  peak strain (%), flutter frequency (Hz), settling time (s) and collision errors.

  Test fan on/off while walking, dancing, sitting, raising arms and holding instruments. Verify no
  detached seams, uncontrolled lifting through the body, permanent length changes or
  frame-rate-dependent motion. Use reference videos or measured garment samples to calibrate.

  Evidence and tuning note
  The airflow ranges and test speeds are proposed engineering presets, not measured garment-specific
  thresholds. Actual behavior depends on construction, fit, exposure and material properties.




DMX Studio | Clothing movement reference                                                                        10
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 11




   Instrument contact and garment
   deformation
   Contact is local, not a global resize
   When an instrument presses against a performer, cloth is trapped between the instrument and the body.
   Air gaps collapse, loose material is displaced toward the edges, and tension or folds develop around the
   contact patch. The garment does not automatically become shorter everywhere. A hem may rise if friction
   pulls fabric upward; it may fall again when contact releases. Preserve the original garment rest
   dimensions.

   Guitars and basses
   An electric guitar or bass typically contacts the abdomen, hip or lower chest depending on strap length,
   body shape and playing posture. A loose cotton shirt can bunch above the upper edge and flatten behind
   the guitar. A fitted stretch top shows smaller folds and local tension. An acoustic guitar has a deeper body
   and may contact a larger area; the strumming forearm can also compress a sleeve against its rim. When
   the guitar swings outward, the trapped fabric should release progressively.

   Straps and harnesses
   Model straps as finite-width collision surfaces following the shoulder and torso. A loaded strap can flatten
   a padded jacket shoulder, compress a knit top and pull loose fabric diagonally through friction. Strap
   width, tension, padding, instrument mass and position influence the effect. Do not simulate a strap as a
   line that cuts into skin or passes through clothing. Include adjustable strap length and allow sliding unless
   an attachment prevents it.

   Body shape and outfit examples
   A male performer in an oversized tee may develop broad folds above a low-slung bass; a female
   performer in a fitted stage bodysuit may show mostly local compression and tension. A blouse, bustier,
   blazer or dress can be worn by any character. Fit the instrument to actual chest, bust, abdomen and hip
   geometry rather than assigning contact offsets by gender. A rigid corset or structured jacket requires
   different bending behavior from a soft knit.

   Pressure and visual response
   For an approximate load model, mean pressure equals normal force divided by contact area. This is a
   diagnostic, not a prescription for tissue deformation. Cloth compression should primarily reduce air gaps
   and loft; do not shrink the body or flatten anatomical features to make the instrument fit. Use subtle
   shading and fold changes where geometry alone cannot show fine compression.




DMX Studio | Clothing movement reference                                                                           11
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 12




   Performance actions and stage
   equipment
   Singers and microphones
   A handheld microphone usually does not touch the torso during singing, but may brush a jacket or shirt
   when lowered to the chest or hip. Raising an arm pulls the sleeve and may lift the shirt hem. Holding a
   microphone with both hands brings sleeves toward the chest. A microphone cable can drag across
   clothing; a wireless bodypack can pull a waistband or pocket. A stand should collide only when touched,
   not simply because it is nearby.

   Keyboardists and pianists
   Seated playing bends hips and knees, compresses fabric at the lap and waist, and stretches the back of a
   fitted jacket. Reaching across keys changes shoulder and sleeve tension. A standing player leaning
   toward a keyboard may brush its front edge with a shirt or jacket. Keep cuffs outside the keybed and
   preserve wrist mobility; do not attach sleeves to keys.

   Drummers and percussionists
   Seated drummers repeatedly flex hips, knees, shoulders and elbows. Trousers bunch behind knees and
   at the lap; sleeves move with strokes. The stool compresses the seat of trousers or a skirt. A drum or rim
   may touch a leg or sleeve only where actual geometry meets. Foot pedal actions move trouser hems
   around ankles. A marching drum harness creates sustained pressure at shoulders and torso.

   Other instruments
   A violin rests near the shoulder and collar, potentially compressing a jacket lapel or blouse; bowing moves
   the opposite sleeve. A saxophone neck strap loads the collar and the instrument may touch the abdomen.
   A cello can contact the chest and inner legs, displacing trousers or a skirt. Trumpets and flutes are usually
   held away from the torso; their main clothing effects come from arm posture unless contact occurs.

   Stage movement and choreography
   Support walking, running, jumping, kneeling, lunging, head turns, leaning back, spinning, dancing,
   reaching toward fans and lifting instruments overhead. During a jump, loose cloth lags and then settles on
   landing. A spin can flare a skirt or coat; a strapped guitar limits motion only where it actually contacts the
   cloth. Stage monitors, chairs, benches and other performers may create temporary contact. Avoid
   automatic collisions with objects outside reach.




DMX Studio | Clothing movement reference                                                                            12
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 13




   Materials, airflow and layered contact
   Material-dependent response
   Chiffon and lightweight silk can gather into fine folds around a guitar edge and flutter outside the contact
   patch. Satin may show pronounced moving highlights. Cotton jersey stretches and recovers; woven
   cotton tends to crease. Denim forms broader, stiffer folds. Leather resists bending and may bridge over
   small gaps. Velvet or padded fabric can show reduced loft or changed shading under a strap. Sequins
   and embellishments add mass and stiffness and need simplified collision proxies.

   Fan plus instrument
   Calculate wind on exposed panels while shielding the area behind the instrument. A fan from stage left
   may lift an open shirt tail while the guitar pins its center. A scarf or long sleeve may stream around the
   instrument, but must not pass through it. When the performer turns, update both airflow exposure and
   contact normals. When the instrument is lifted away, cloth can spring back and then respond to the fan.

   Layering and friction
   Resolve body, underlayer, outer garment, strap and instrument in their actual local order. A strap may sit
   over a jacket or under an open coat depending on the outfit. Smooth lining may slide more readily than a
   rough knit, but friction depends on both surfaces. Use static friction for sticking and dynamic friction for
   sliding. Do not permanently pin vertices just because they touched an instrument.

   Suggested calibration scenarios
   Use instrument-to-body clearances of 0, 5, 15 and 30 mm as test cases, not universal wearing distances.
   Test strap widths of 25, 50 and 75 mm and vary load and padding independently. Test fan speeds of 0, 1,
   3 and 7 m/s with the same pose. Compare a fitted top, loose blouse, denim jacket and flowing dress.
   Record local displacement in mm, strain, contact area and release time. These are engineering test
   inputs, not measured garment-specific standards.

   Continuity and modesty
   Preserve closures, seams, garment coverage and the intended layering during movement. If an outfit
   cannot accommodate an instrument pose without severe intersections, adjust the instrument placement
   or pose within allowed limits and flag the incompatible combination rather than hiding body geometry or
   tearing the garment.




DMX Studio | Clothing movement reference                                                                          13
 DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE 14




   Implementation and acceptance tests
   Rig and asset requirements
   Give each instrument a rigid transform, simplified collision hulls with rounded edges, contact zones, grip
   sockets and optional strap anchors. Use separate colliders for neck, body and relevant protrusions. Drive
   hand IK from grip sockets and maintain realistic elbow and wrist limits. Strap endpoints follow the
   instrument; the strap path conforms to the shoulder and garment. Support instrument pickup, playing,
   repositioning and release states.

   Simulation order
   1. Evaluate body animation and IK. 2. Update instrument and strap transforms. 3. Update body and
   equipment collision proxies. 4. Apply gravity, relative airflow and inertia to cloth. 5. Solve stretch, bending,
   seams, body collision, layer collision, instrument contact and friction iteratively. 6. Update render mesh
   and normals. Use fixed time steps, swept collision for fast movement and warm-started constraints where
   appropriate.

   Contact parameters and performance
   Store collision thickness, friction pair, contact compliance, garment loft, material stretch and bending, and
   instrument contact priority. Start with a 60 Hz simulation step and 2-4 substeps as a profiling baseline, not
   a guaranteed setting. Use simplified hulls and coarse cloth meshes for older hardware; use pose
   correctives and contact-driven blend shapes for distant characters. Blend between detail levels without
   popping.

   Acceptance tests
   Test a guitarist raising and lowering the guitar while wearing a loose shirt; a bassist turning with a loaded
   strap; a singer lowering a microphone against a blazer; a seated drummer with wide trousers; a
   keyboardist reaching across keys; and a violinist in a blouse. Repeat with different body proportions,
   garment sizes and fan directions. Inspect front, side and rear views, including slow motion and fast
   transitions.

   Pass criteria
   No persistent visible penetration, detached seams, strap clipping, global garment shrinkage, or sudden
   snapping on release. Contact folds should follow the instrument edge, exposed cloth should still move,
   and the garment should recover when released. Log maximum penetration, strain, contact duration,
   settling time and frame cost. Calibrate against reference footage; do not treat the example values as
   validated measurements.




DMX Studio | Clothing movement reference                                                                              14
```
