BEGIN;

-- ============================================
-- MIGRATION 007b
-- ACTIVITY ACCESS AND INITIALIZATION
-- ============================================


-- ============================================
-- 1. VALIDATE STUDENT ACTIVITY ACCESS
-- ============================================

CREATE OR REPLACE FUNCTION public.can_access_learning_activity(
    p_class_learning_content_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_activity record;
    v_enrollment_id uuid;
BEGIN

    IF auth.uid() IS NULL THEN
        RETURN FALSE;
    END IF;

    SELECT
        clc.id,
        clc.class_id,
        clc.class_topic_id,
        clc.display_order,
        clc.is_visible,
        clc.release_at,
        lc.status AS content_status,
        lc.content_type,
        c.status AS class_status,
        COALESCE(
            cls.require_sequential_progress,
            FALSE
        ) AS require_sequential_progress,
        COALESCE(
            cls.enable_simulations,
            TRUE
        ) AS enable_simulations,
        COALESCE(
            cls.enable_r_labs,
            TRUE
        ) AS enable_r_labs

    INTO v_activity

    FROM public.class_learning_content clc

    JOIN public.learning_content lc
        ON lc.id = clc.content_id

    JOIN public.classes c
        ON c.id = clc.class_id

    LEFT JOIN public.class_learning_settings cls
        ON cls.class_id = clc.class_id

    WHERE clc.id = p_class_learning_content_id;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;


    -- Class must be active.

    IF v_activity.class_status <> 'active' THEN
        RETURN FALSE;
    END IF;


    -- Student must be enrolled.

    IF NOT public.is_enrolled_student(
        v_activity.class_id
    ) THEN
        RETURN FALSE;
    END IF;


    -- Content must be published and visible.

    IF v_activity.content_status <> 'published'
        OR NOT v_activity.is_visible
    THEN
        RETURN FALSE;
    END IF;


    -- Respect the release date.

    IF v_activity.release_at IS NOT NULL
        AND v_activity.release_at > now()
    THEN
        RETURN FALSE;
    END IF;


    -- Respect class-level activity settings.

    IF v_activity.content_type = 'simulation'
        AND NOT v_activity.enable_simulations
    THEN
        RETURN FALSE;
    END IF;

    IF v_activity.content_type = 'r_lab'
        AND NOT v_activity.enable_r_labs
    THEN
        RETURN FALSE;
    END IF;


    -- Retrieve the student's enrollment.

    SELECT e.id
    INTO v_enrollment_id
    FROM public.class_enrollments e
    WHERE e.class_id = v_activity.class_id
      AND e.student_id = auth.uid()
      AND e.status = 'enrolled';

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;


    -- Check earlier required activities
    -- within the same class topic.

    IF v_activity.require_sequential_progress THEN

        IF EXISTS (
            SELECT 1
            FROM public.class_learning_content previous

            JOIN public.learning_content lc
                ON lc.id = previous.content_id

            LEFT JOIN public.student_content_progress sp
                ON sp.class_learning_content_id = previous.id
                AND sp.enrollment_id = v_enrollment_id

            WHERE previous.class_id = v_activity.class_id
              AND previous.class_topic_id =
                  v_activity.class_topic_id

              AND previous.display_order <
                  v_activity.display_order

              AND previous.is_required = TRUE
              AND previous.is_visible = TRUE
              AND lc.status = 'published'

              AND (
                  previous.release_at IS NULL
                  OR previous.release_at <= now()
              )

              AND (
                  lc.content_type <> 'simulation'
                  OR v_activity.enable_simulations
              )

              AND (
                  lc.content_type <> 'r_lab'
                  OR v_activity.enable_r_labs
              )

              AND (
                  sp.id IS NULL
                  OR sp.status NOT IN (
                      'completed',
                      'mastered'
                  )
              )
        ) THEN
            RETURN FALSE;
        END IF;

    END IF;

    RETURN TRUE;

END;
$$;


-- ============================================
-- 2. START OR RESUME A LEARNING ACTIVITY
-- ============================================

CREATE OR REPLACE FUNCTION public.start_learning_activity(
    p_class_learning_content_id uuid
)
RETURNS public.student_content_progress
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_class_id uuid;
    v_enrollment_id uuid;
    v_progress public.student_content_progress;
BEGIN

    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;


    -- Verify access.

    IF NOT public.can_access_learning_activity(
        p_class_learning_content_id
    ) THEN
        RAISE EXCEPTION
            'This learning activity is not available to you';
    END IF;


    -- Identify the class.

    SELECT class_id
    INTO v_class_id
    FROM public.class_learning_content
    WHERE id = p_class_learning_content_id;


    -- Identify the student's enrollment.

    SELECT id
    INTO v_enrollment_id
    FROM public.class_enrollments
    WHERE class_id = v_class_id
      AND student_id = auth.uid()
      AND status = 'enrolled';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active enrollment required';
    END IF;


    -- Initialize or resume progress.
    -- Existing scores and completion are preserved.

    INSERT INTO public.student_content_progress AS sp (
        class_id,
        enrollment_id,
        class_learning_content_id,
        status,
        percent_complete,
        started_at,
        last_accessed_at
    )
    VALUES (
        v_class_id,
        v_enrollment_id,
        p_class_learning_content_id,
        'in_progress',
        0,
        now(),
        now()
    )

    ON CONFLICT (
        enrollment_id,
        class_learning_content_id
    )

    DO UPDATE SET

        last_accessed_at = now(),

        started_at = COALESCE(
            sp.started_at,
            now()
        ),

        status = CASE
            WHEN sp.status = 'not_started'
            THEN 'in_progress'::public.content_progress_status
            ELSE sp.status
        END

    RETURNING * INTO v_progress;


    -- Record activity access.

    INSERT INTO public.student_learning_events (
        progress_id,
        event_type,
        event_data
    )
    VALUES (
        v_progress.id,
        'activity_accessed',
        jsonb_build_object(
            'class_learning_content_id',
            p_class_learning_content_id
        )
    );

    RETURN v_progress;

END;
$$;


-- ============================================
-- 3. RETRIEVE PERSONAL CLASS PROGRESS
-- ============================================

CREATE OR REPLACE FUNCTION public.get_my_class_progress(
    p_class_id uuid
)
RETURNS SETOF public.student_content_progress
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN

    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    IF NOT public.is_enrolled_student(p_class_id) THEN
        RAISE EXCEPTION 'Class access denied';
    END IF;

    RETURN QUERY

    SELECT sp.*

    FROM public.student_content_progress sp

    JOIN public.class_enrollments e
        ON e.id = sp.enrollment_id
        AND e.class_id = sp.class_id

    WHERE sp.class_id = p_class_id
      AND e.student_id = auth.uid()
      AND e.status = 'enrolled'

    ORDER BY sp.created_at;

END;
$$;


-- ============================================
-- 4. SECURE FUNCTION PERMISSIONS
-- ============================================

REVOKE ALL ON FUNCTION
    public.can_access_learning_activity(uuid),
    public.start_learning_activity(uuid),
    public.get_my_class_progress(uuid)
FROM PUBLIC, anon, authenticated;


GRANT EXECUTE ON FUNCTION
    public.can_access_learning_activity(uuid),
    public.start_learning_activity(uuid),
    public.get_my_class_progress(uuid)
TO authenticated;

COMMIT;