BEGIN;

-- ============================================
-- MIGRATION 007
-- STUDENT LEARNING PROGRESS
-- ============================================

-- 1. PROGRESS STATUS

CREATE TYPE public.content_progress_status AS ENUM (
    'not_started',
    'in_progress',
    'completed',
    'mastered'
);

-- 2. ATTEMPT STATUS

CREATE TYPE public.activity_attempt_status AS ENUM (
    'started',
    'submitted',
    'graded',
    'abandoned'
);

-- 3. COMPOSITE KEYS FOR CLASS INTEGRITY

ALTER TABLE public.class_enrollments
ADD CONSTRAINT enrollment_id_class_unique
UNIQUE (id, class_id);

ALTER TABLE public.class_learning_content
ADD CONSTRAINT class_content_id_class_unique
UNIQUE (id, class_id);

-- ============================================
-- 4. STUDENT CONTENT PROGRESS
-- ============================================

CREATE TABLE public.student_content_progress (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    class_id uuid NOT NULL,

    enrollment_id uuid NOT NULL,

    class_learning_content_id uuid NOT NULL,

    status public.content_progress_status
        NOT NULL DEFAULT 'not_started',

    percent_complete numeric(5,2)
        NOT NULL DEFAULT 0
        CHECK (percent_complete BETWEEN 0 AND 100),

    attempt_count integer
        NOT NULL DEFAULT 0
        CHECK (attempt_count >= 0),

    best_score numeric(5,2)
        CHECK (best_score BETWEEN 0 AND 100),

    latest_score numeric(5,2)
        CHECK (latest_score BETWEEN 0 AND 100),

    time_spent_seconds integer
        NOT NULL DEFAULT 0
        CHECK (time_spent_seconds >= 0),

    started_at timestamptz,

    completed_at timestamptz,

    last_accessed_at timestamptz,

    created_at timestamptz NOT NULL DEFAULT now(),

    updated_at timestamptz NOT NULL DEFAULT now(),

    CONSTRAINT progress_enrollment_fk
        FOREIGN KEY (enrollment_id, class_id)
        REFERENCES public.class_enrollments(id, class_id)
        ON DELETE RESTRICT,

    CONSTRAINT progress_content_fk
        FOREIGN KEY (class_learning_content_id, class_id)
        REFERENCES public.class_learning_content(id, class_id)
        ON DELETE RESTRICT,

    UNIQUE (enrollment_id, class_learning_content_id)
);

-- ============================================
-- 5. STUDENT ACTIVITY ATTEMPTS
-- ============================================

CREATE TABLE public.student_activity_attempts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    progress_id uuid NOT NULL
        REFERENCES public.student_content_progress(id)
        ON DELETE RESTRICT,

    attempt_number integer NOT NULL
        CHECK (attempt_number > 0),

    status public.activity_attempt_status
        NOT NULL DEFAULT 'started',

    score numeric CHECK (score >= 0),

    total_points numeric CHECK (total_points > 0),

    percent_score numeric(5,2)
        GENERATED ALWAYS AS (
            CASE
                WHEN total_points > 0
                THEN ROUND(score * 100 / total_points, 2)
                ELSE NULL
            END
        ) STORED,

    passed boolean,

    time_spent_seconds integer
        NOT NULL DEFAULT 0
        CHECK (time_spent_seconds >= 0),

    started_at timestamptz NOT NULL DEFAULT now(),

    submitted_at timestamptz,

    graded_at timestamptz,

    graded_by uuid REFERENCES public.profiles(id),

    feedback text,

    created_at timestamptz NOT NULL DEFAULT now(),

    CHECK (
        score IS NULL
        OR (
            total_points IS NOT NULL
            AND score <= total_points
        )
    ),

    UNIQUE (progress_id, attempt_number),

    UNIQUE (id, progress_id)
);

-- ============================================
-- 6. STUDENT ACTIVITY SUBMISSIONS
-- ============================================

CREATE TABLE public.student_activity_submissions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    progress_id uuid NOT NULL
        REFERENCES public.student_content_progress(id)
        ON DELETE RESTRICT,

    attempt_id uuid,

    submission_type text NOT NULL,

    response_text text,

    submission_data jsonb NOT NULL DEFAULT '{}'::jsonb,

    submitted_at timestamptz NOT NULL DEFAULT now(),

    updated_at timestamptz NOT NULL DEFAULT now(),

    CONSTRAINT submission_attempt_fk
        FOREIGN KEY (attempt_id, progress_id)
        REFERENCES public.student_activity_attempts(
            id, progress_id
        )
        ON DELETE RESTRICT
);

-- ============================================
-- 7. STUDENT LEARNING EVENTS
-- ============================================

CREATE TABLE public.student_learning_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    progress_id uuid NOT NULL
        REFERENCES public.student_content_progress(id)
        ON DELETE RESTRICT,

    event_type text NOT NULL,

    event_data jsonb NOT NULL DEFAULT '{}'::jsonb,

    created_at timestamptz NOT NULL DEFAULT now()
);

-- ============================================
-- 8. PERFORMANCE INDEXES
-- ============================================

CREATE INDEX idx_progress_class
ON public.student_content_progress(class_id);

CREATE INDEX idx_progress_enrollment
ON public.student_content_progress(enrollment_id);

CREATE INDEX idx_progress_content
ON public.student_content_progress(
    class_learning_content_id
);

CREATE INDEX idx_progress_status
ON public.student_content_progress(status);

CREATE INDEX idx_attempts_progress
ON public.student_activity_attempts(progress_id);

CREATE INDEX idx_submissions_progress
ON public.student_activity_submissions(progress_id);

CREATE INDEX idx_events_progress_time
ON public.student_learning_events(
    progress_id, created_at DESC
);

-- ============================================
-- 9. ENABLE ROW LEVEL SECURITY
-- ============================================

ALTER TABLE public.student_content_progress
ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.student_activity_attempts
ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.student_activity_submissions
ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.student_learning_events
ENABLE ROW LEVEL SECURITY;

-- ============================================
-- 10. RESTRICT DIRECT CLIENT ACCESS
-- ============================================

REVOKE ALL ON TABLE
    public.student_content_progress,
    public.student_activity_attempts,
    public.student_activity_submissions,
    public.student_learning_events
FROM PUBLIC, anon, authenticated;

COMMIT;